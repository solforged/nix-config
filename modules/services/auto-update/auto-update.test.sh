#!/usr/bin/env bash
# Unit tests for modules/services/auto-update/nix-config-auto-update.
set -euo pipefail

script_dir="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
updater="$script_dir/nix-config-auto-update"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$HOME"

# Generate two ephemeral ed25519 signing keys: one trusted, one untrusted.
ssh-keygen -q -t ed25519 -N "" -C "trusted-test" -f "$tmp/trusted"
ssh-keygen -q -t ed25519 -N "" -C "untrusted-test" -f "$tmp/untrusted"

trusted_pub="$(cat "$tmp/trusted.pub")"
printf 'sol@sowilo.io namespaces="git" %s\n' "$trusted_pub" >"$tmp/allowed_signers"
printf '# comment only\n\n' >"$tmp/empty_signers"

git init -q --bare -b main "$tmp/remote.git"
git clone -q "$tmp/remote.git" "$tmp/work"
git -C "$tmp/work" config user.name "Test User"
git -C "$tmp/work" config user.email "sol@sowilo.io"
git -C "$tmp/work" config gpg.format ssh
git -C "$tmp/work" config user.signingkey "$tmp/trusted.pub"
git -C "$tmp/work" config commit.gpgsign false

run_updater() {
    local signers="$1"
    shift
    bash "$updater" \
        --repo "$tmp/remote.git" \
        --branch main \
        --host sigil \
        --platform darwin \
        --state-dir "$tmp/state" \
        --allowed-signers "$signers" \
        "$@"
}

# Seed an initial trusted signed commit c1.
printf 'v1\n' >"$tmp/work/file.txt"
git -C "$tmp/work" add file.txt
git -C "$tmp/work" commit -q -S -m "Initial signed commit"
c1="$(git -C "$tmp/work" rev-parse HEAD)"
git -C "$tmp/work" push -q origin main

# 1. Empty allowed_signers must fail closed.
if run_updater "$tmp/empty_signers" --dry-run >/dev/null 2>&1; then
    echo "FAIL: expected empty allowed_signers to fail closed" >&2
    exit 1
fi

# 2. Valid G signed commit succeeds on initial pull in --dry-run.
out="$(run_updater "$tmp/allowed_signers" --dry-run)"
case "$out" in
    *"verified $c1"*) ;;
    *)
        echo "FAIL: expected verified $c1, got: $out" >&2
        exit 1
        ;;
esac

# Simulate c1 having been applied, then push a fast-forward signed commit c2.
printf '%s\n' "$c1" >"$tmp/state/last-applied-rev"
printf 'v2\n' >"$tmp/work/file.txt"
git -C "$tmp/work" add file.txt
git -C "$tmp/work" commit -q -S -m "Fast-forward signed commit"
c2="$(git -C "$tmp/work" rev-parse HEAD)"
git -C "$tmp/work" push -q origin main

out="$(run_updater "$tmp/allowed_signers" --dry-run)"
case "$out" in
    *"verified $c2"*) ;;
    *)
        echo "FAIL: expected verified fast-forward $c2, got: $out" >&2
        exit 1
        ;;
esac

# Record c2 as applied for subsequent rejection tests.
printf '%s\n' "$c2" >"$tmp/state/last-applied-rev"

# 3. Unsigned commit must be rejected.
printf 'v3-unsigned\n' >"$tmp/work/file.txt"
git -C "$tmp/work" add file.txt
git -C "$tmp/work" commit -q --no-gpg-sign -m "Unsigned commit"
git -C "$tmp/work" push -q origin main

if run_updater "$tmp/allowed_signers" --dry-run >/dev/null 2>&1; then
    echo "FAIL: expected unsigned commit to be rejected" >&2
    exit 1
fi

# 4. Commit signed by an untrusted key must be rejected.
git -C "$tmp/work" reset -q --hard "$c2"
printf 'v3-untrusted\n' >"$tmp/work/file.txt"
git -C "$tmp/work" add file.txt
git -C "$tmp/work" -c user.signingkey="$tmp/untrusted.pub" commit -q -S -m "Untrusted signed commit"
git -C "$tmp/work" push -q --force origin main

if run_updater "$tmp/allowed_signers" --dry-run >/dev/null 2>&1; then
    echo "FAIL: expected untrusted key commit to be rejected" >&2
    exit 1
fi

# 5. Non-fast-forward rewind with a valid trusted signature must still be rejected.
git -C "$tmp/work" reset -q --hard "$c1"
printf 'v2-diverged\n' >"$tmp/work/file.txt"
git -C "$tmp/work" add file.txt
git -C "$tmp/work" commit -q -S -m "Diverged signed commit"
git -C "$tmp/work" push -q --force origin main

if run_updater "$tmp/allowed_signers" --dry-run >/dev/null 2>&1; then
    echo "FAIL: expected non-fast-forward rewind to be rejected" >&2
    exit 1
fi

# 6. A trusted signature on top of an unsigned commit must not vouch for it.
git -C "$tmp/work" reset -q --hard "$c2"
printf 'v3-unsigned\n' >"$tmp/work/file.txt"
git -C "$tmp/work" add file.txt
git -C "$tmp/work" commit -q --no-gpg-sign -m "Unsigned commit"
printf 'v4\n' >"$tmp/work/file.txt"
git -C "$tmp/work" add file.txt
git -C "$tmp/work" commit -q -S -m "Signed commit on top"
git -C "$tmp/work" push -q --force origin main

if out="$(run_updater "$tmp/allowed_signers" --dry-run 2>&1)"; then
    echo "FAIL: expected an unsigned commit below a signed one to be rejected" >&2
    exit 1
fi
case "$out" in
    *"without a trusted signature"*) ;;
    *)
        echo "FAIL: expected the unsigned commit to be named, got: $out" >&2
        exit 1
        ;;
esac

# Restore remote main to fast-forward c2 from c1 for lock tests.
git -C "$tmp/work" reset -q --hard "$c2"
git -C "$tmp/work" push -q --force origin main
printf '%s\n' "$c1" >"$tmp/state/last-applied-rev"

# 7. Stale lock (dead PID) must be reclaimed automatically and cleaned on exit.
(:) &
dead_pid=$!
wait "$dead_pid"
mkdir -p "$tmp/state/lock"
printf '%s\n' "$dead_pid" >"$tmp/state/lock/pid"

out="$(run_updater "$tmp/allowed_signers" --dry-run)"
case "$out" in
    *"verified $c2"*) ;;
    *)
        echo "FAIL: expected stale lock reclaim and verified $c2, got: $out" >&2
        exit 1
        ;;
esac
if [ -d "$tmp/state/lock" ]; then
    echo "FAIL: lock directory was not removed on exit" >&2
    exit 1
fi

# 8. Active lock (live PID) must not be reclaimed.
mkdir -p "$tmp/state/lock"
printf '%s\n' "$$" >"$tmp/state/lock/pid"
if run_updater "$tmp/allowed_signers" --dry-run >/dev/null 2>&1; then
    echo "FAIL: expected live lock to block concurrent run" >&2
    exit 1
fi
rm -rf "$tmp/state/lock"

echo "PASS: auto-update.test.sh (8/8)"
