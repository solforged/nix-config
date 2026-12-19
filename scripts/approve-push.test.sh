#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
approve_push="$script_dir/approve-push"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$tmp/gitconfig"
mkdir -p "$HOME"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_eq() {
    local actual="$1"
    local expected="$2"
    local msg="$3"
    if [ "$actual" != "$expected" ]; then
        fail "$msg (expected '$expected', got '$actual')"
    fi
}

# Generate an ephemeral SSH signing key for the simulated phone (neos).
ssh-keygen -q -t ed25519 -N "" -C "neos@test.local" -f "$tmp/id_ed25519"
allowed_signers="$tmp/allowed_signers"
printf 'neos@test.local namespaces="git" %s\n' "$(cat "$tmp/id_ed25519.pub")" >"$allowed_signers"

git config --global user.name "Test Approver"
git config --global user.email "neos@test.local"
git config --global init.defaultBranch main
git config --global gpg.format ssh
git config --global user.signingkey "$tmp/id_ed25519.pub"
git config --global gpg.ssh.allowedSignersFile "$allowed_signers"
git config --global commit.gpgsign false

# Create bare remote, agent clone (no signing), and phone clone.
git init -q --bare "$tmp/remote.git"
git clone -q "$tmp/remote.git" "$tmp/agent"
git -C "$tmp/agent" config commit.gpgsign false
printf 'initial\n' >"$tmp/agent/README.txt"
git -C "$tmp/agent" add README.txt
git -C "$tmp/agent" commit -q -m "Initial commit"
git -C "$tmp/agent" push -q -u origin main

git clone -q "$tmp/remote.git" "$tmp/phone"

# Test 1: valid fast-forward feature branch signs and pushes G commits.
git -C "$tmp/agent" checkout -q -b feat/valid main
printf 'one\n' >"$tmp/agent/one.txt"
git -C "$tmp/agent" add one.txt
git -C "$tmp/agent" commit -q -m "Add first file"
printf 'two\n' >"$tmp/agent/two.txt"
git -C "$tmp/agent" add two.txt
git -C "$tmp/agent" commit -q -m "Add second file"
git -C "$tmp/agent" push -q -u origin feat/valid

base_main="$(git -C "$tmp/remote.git" rev-parse refs/heads/main)"
"$approve_push" --yes feat/valid "$tmp/phone" >/dev/null

new_main="$(git -C "$tmp/remote.git" rev-parse refs/heads/main)"
[ "$new_main" != "$base_main" ] || fail "test 1: remote main did not advance"
pushed_count="$(git -C "$tmp/remote.git" rev-list --count "${base_main}..${new_main}")"
assert_eq "$pushed_count" "2" "test 1: expected 2 commits pushed"

for commit in $(git -C "$tmp/remote.git" rev-list "${base_main}..${new_main}"); do
    sig="$(git -C "$tmp/remote.git" log -1 --format='%G?' "$commit")"
    assert_eq "$sig" "G" "test 1: expected trusted G signature on $commit"
done
printf 'ok: test 1 (valid fast-forward signs and pushes G commits)\n'

# Test 2: --dry-run previews without modifying local main or pushing.
git -C "$tmp/agent" fetch -q origin main
git -C "$tmp/agent" checkout -q -b feat/dry-run origin/main
printf 'dry\n' >"$tmp/agent/dry.txt"
git -C "$tmp/agent" add dry.txt
git -C "$tmp/agent" commit -q -m "Add dry-run file"
git -C "$tmp/agent" push -q -u origin feat/dry-run

remote_before="$(git -C "$tmp/remote.git" rev-parse refs/heads/main)"
local_before="$(git -C "$tmp/phone" rev-parse refs/heads/main)"
dry_out="$("$approve_push" --dry-run feat/dry-run "$tmp/phone")"
case "$dry_out" in
    *"Add dry-run file"* | *"dry-run:"*) ;;
    *) fail "test 2: unexpected dry-run output: $dry_out" ;;
esac
assert_eq "$(git -C "$tmp/remote.git" rev-parse refs/heads/main)" "$remote_before" \
    "test 2: dry-run pushed to remote"
assert_eq "$(git -C "$tmp/phone" rev-parse refs/heads/main)" "$local_before" \
    "test 2: dry-run mutated local main"
printf 'ok: test 2 (--dry-run previews without pushing or mutating)\n'

# Test 3: dirty working tree fails cleanly.
printf 'dirty\n' >"$tmp/phone/untracked.txt"
if "$approve_push" --yes feat/dry-run "$tmp/phone" >/dev/null 2>&1; then
    fail "test 3: dirty working tree should fail"
fi
assert_eq "$(git -C "$tmp/remote.git" rev-parse refs/heads/main)" "$remote_before" \
    "test 3: dirty tree run mutated remote"
rm -f "$tmp/phone/untracked.txt"
printf 'ok: test 3 (dirty working tree rejected)\n'

# Test 4: interactive prompt abort ('n') does not push.
if printf 'n\n' | "$approve_push" feat/dry-run "$tmp/phone" >/dev/null 2>&1; then
    fail "test 4: declined prompt should exit non-zero"
fi
assert_eq "$(git -C "$tmp/remote.git" rev-parse refs/heads/main)" "$remote_before" \
    "test 4: declined prompt pushed to remote"
printf 'ok: test 4 (declined prompt aborts cleanly)\n'

# Test 5: non-fast-forward branch fails cleanly.
git -C "$tmp/agent" checkout -q -b feat/stale "$base_main"
printf 'stale\n' >"$tmp/agent/stale.txt"
git -C "$tmp/agent" add stale.txt
git -C "$tmp/agent" commit -q -m "Diverged stale commit"
git -C "$tmp/agent" push -q -u origin feat/stale

if "$approve_push" --yes feat/stale "$tmp/phone" >/dev/null 2>&1; then
    fail "test 5: non-fast-forward branch should fail"
fi
assert_eq "$(git -C "$tmp/remote.git" rev-parse refs/heads/main)" "$remote_before" \
    "test 5: non-fast-forward run mutated remote"
printf 'ok: test 5 (non-fast-forward branch rejected)\n'

# Test 6: failed verification while checked out on target rolls back cleanly.
ssh-keygen -q -t ed25519 -N "" -C "other@test.local" -f "$tmp/id_other"
other_signers="$tmp/other_signers"
printf 'other@test.local namespaces="git" %s\n' "$(cat "$tmp/id_other.pub")" >"$other_signers"
git config --global gpg.ssh.allowedSignersFile "$other_signers"

git -C "$tmp/phone" checkout -q main
phone_before="$(git -C "$tmp/phone" rev-parse refs/heads/main)"
if "$approve_push" --yes feat/dry-run "$tmp/phone" >/dev/null 2>&1; then
    fail "test 6: untrusted signer should fail verification"
fi
assert_eq "$(git -C "$tmp/phone" symbolic-ref --short HEAD)" "main" \
    "test 6: should remain on main after rollback"
assert_eq "$(git -C "$tmp/phone" rev-parse refs/heads/main)" "$phone_before" \
    "test 6: local main ref should roll back to pre-run commit"
assert_eq "$(git -C "$tmp/phone" status --porcelain)" "" \
    "test 6: rollback on target branch should leave a clean index and worktree"
assert_eq "$(git -C "$tmp/remote.git" rev-parse refs/heads/main)" "$remote_before" \
    "test 6: failed verification must not push to remote"
printf 'ok: test 6 (rollback on target branch restores ref, index, and worktree cleanly)\n'

# Test 7: works when allowedSignersFile is unset (verifies against user.signingkey).
git config --global --unset gpg.ssh.allowedSignersFile
"$approve_push" --yes feat/dry-run "$tmp/phone" >/dev/null 2>&1
final_main="$(git -C "$tmp/remote.git" rev-parse refs/heads/main)"
[ "$final_main" != "$remote_before" ] || fail "test 7: remote main did not advance without allowedSignersFile"
final_sig="$(git -C "$tmp/remote.git" -c "gpg.ssh.allowedSignersFile=$allowed_signers" log -1 --format='%G?' "$final_main")"
assert_eq "$final_sig" "G" "test 7: commit should still verify as G against allowed_signers"
printf 'ok: test 7 (works without allowedSignersFile and produces valid signature)\n'

printf 'all approve-push tests passed\n'
