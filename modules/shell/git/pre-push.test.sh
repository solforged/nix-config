#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
hook="$script_dir/pre-push"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
export GITLEAKS
GITLEAKS="$(command -v gitleaks)"
mkdir -p "$HOME"

# Generate trusted and untrusted ephemeral SSH signing keys.
ssh-keygen -q -t ed25519 -N "" -C "trusted@test" -f "$tmp/trusted_key"
ssh-keygen -q -t ed25519 -N "" -C "untrusted@test" -f "$tmp/untrusted_key"

allowed_signers="$tmp/allowed_signers"
printf 'sol@sowilo.io namespaces="git" %s\n' "$(cat "$tmp/trusted_key.pub")" >"$allowed_signers"

setup_pair() {
    local slug="$1"
    local remote_dir="$tmp/remotes/$slug.git"
    local work_dir="$tmp/work/$slug"
    mkdir -p "$(dirname "$remote_dir")" "$(dirname "$work_dir")"
    git init -q --bare -b main "$remote_dir"
    git init -q -b main "$work_dir"
    git -C "$work_dir" remote add origin "$remote_dir"
    git -C "$work_dir" config user.name "solforged"
    git -C "$work_dir" config user.email "sol@sowilo.io"
    git -C "$work_dir" config gpg.format ssh
    git -C "$work_dir" config gpg.ssh.allowedSignersFile "$allowed_signers"
    git -C "$work_dir" config commit.gpgsign false
    printf '%s\n' "$work_dir"
}

run_hook() {
    local work_dir="$1"
    local input="$2"
    local remote_url
    remote_url="$(git -C "$work_dir" remote get-url origin)"
    (cd "$work_dir" && printf '%s' "$input" | sh "$hook" origin "$remote_url")
}

zero_sha="0000000000000000000000000000000000000000"

# 1. Valid G-signed commit pushed to solforged/nix-config passes.
repo="$(setup_pair "solforged/nix-config")"
git -C "$repo" config user.signingkey "$tmp/trusted_key.pub"
printf 'hello\n' >"$repo/readme.txt"
git -C "$repo" add readme.txt
git -C "$repo" commit -q -S -m "Add signed readme"
sha="$(git -C "$repo" rev-parse HEAD)"
run_hook "$repo" "refs/heads/main $sha refs/heads/main $zero_sha"$'\n'
printf 'ok 1: valid G-signed commit passes on solforged/nix-config\n'

# 2. Unsigned commit pushed to solforged/nix-config is rejected.
repo="$(setup_pair "solforged/nix-config-unsigned")"
# Point origin URL at .../solforged/nix-config.git to trigger default matching.
git -C "$repo" remote set-url origin "$tmp/remotes/solforged/nix-config.git"
printf 'unsigned\n' >"$repo/file.txt"
git -C "$repo" add file.txt
git -C "$repo" commit -q -m "Add unsigned commit"
sha="$(git -C "$repo" rev-parse HEAD)"
if err="$(run_hook "$repo" "refs/heads/main $sha refs/heads/main $zero_sha"$'\n' 2>&1)"; then
    printf 'FAIL 2: unsigned commit unexpectedly passed\n' >&2
    exit 1
fi
grep -q "refusing to push unsigned or untrusted commits" <<<"$err"
printf 'ok 2: unsigned commit rejected on solforged/nix-config\n'

# 3. Commit signed by an untrusted key (sig=U) is rejected on solforged/nix-config.
repo="$(setup_pair "solforged/nix-config-untrusted")"
git -C "$repo" remote set-url origin "$tmp/remotes/solforged/nix-config.git"
git -C "$repo" config user.signingkey "$tmp/untrusted_key.pub"
printf 'untrusted\n' >"$repo/file.txt"
git -C "$repo" add file.txt
git -C "$repo" commit -q -S -m "Add untrusted signed commit"
sha="$(git -C "$repo" rev-parse HEAD)"
if err="$(run_hook "$repo" "refs/heads/main $sha refs/heads/main $zero_sha"$'\n' 2>&1)"; then
    printf 'FAIL 3: untrusted signature unexpectedly passed\n' >&2
    exit 1
fi
grep -q "sig=U" <<<"$err"
printf 'ok 3: untrusted key signature rejected on solforged/nix-config\n'

# 4. Unsigned commit passes through on a non-target repository.
repo="$(setup_pair "other/project")"
printf 'plain\n' >"$repo/file.txt"
git -C "$repo" add file.txt
git -C "$repo" commit -q -m "Add unsigned commit in non-target repo"
sha="$(git -C "$repo" rev-parse HEAD)"
run_hook "$repo" "refs/heads/main $sha refs/heads/main $zero_sha"$'\n'
printf 'ok 4: unsigned commit passes on non-target repo\n'

# 5. Non-target repo with nix-config.requireSignedPush = true rejects unsigned commits.
git -C "$repo" config nix-config.requireSignedPush true
if err="$(run_hook "$repo" "refs/heads/main $sha refs/heads/main $zero_sha"$'\n' 2>&1)"; then
    printf 'FAIL 5: opt-in requireSignedPush unexpectedly allowed unsigned commit\n' >&2
    exit 1
fi
grep -q "refusing to push unsigned or untrusted commits" <<<"$err"
printf 'ok 5: opt-in nix-config.requireSignedPush rejects unsigned commit\n'

# 6. Explicit opt-out on solforged/nix-config allows unsigned push.
repo="$(setup_pair "solforged/nix-config-optout")"
git -C "$repo" remote set-url origin "$tmp/remotes/solforged/nix-config.git"
git -C "$repo" config nix-config.requireSignedPush false
printf 'optout\n' >"$repo/file.txt"
git -C "$repo" add file.txt
git -C "$repo" commit -q -m "Add opt-out commit"
sha="$(git -C "$repo" rev-parse HEAD)"
run_hook "$repo" "refs/heads/main $sha refs/heads/main $zero_sha"$'\n'
printf 'ok 6: explicit nix-config.requireSignedPush=false opts out\n'

# 7. Multi-ref push catches unsigned commit on second ref (stdin preserved).
repo="$(setup_pair "solforged/nix-config-multiref")"
git -C "$repo" remote set-url origin "$tmp/remotes/solforged/nix-config.git"
git -C "$repo" config user.signingkey "$tmp/trusted_key.pub"
printf 'signed\n' >"$repo/a.txt"
git -C "$repo" add a.txt
git -C "$repo" commit -q -S -m "Signed main"
sha_main="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" checkout -q -b topic
printf 'unsigned\n' >"$repo/b.txt"
git -C "$repo" add b.txt
git -C "$repo" commit -q -m "Unsigned topic"
sha_topic="$(git -C "$repo" rev-parse HEAD)"
multi_input="refs/heads/main $sha_main refs/heads/main $zero_sha"$'\n'"refs/heads/topic $sha_topic refs/heads/topic $zero_sha"$'\n'
if err="$(run_hook "$repo" "$multi_input" 2>&1)"; then
    printf 'FAIL 7: multi-ref push missed unsigned second ref\n' >&2
    exit 1
fi
grep -q "Unsigned topic" <<<"$err"
printf 'ok 7: multi-ref push rejects unsigned second branch\n'

printf 'PASS: all 7 pre-push tests passed\n'
