#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
gate="$script_dir/pam-is-remote.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

expect_remote() {
    local label="$1"
    shift
    if ! env -i PATH="$PATH" "$@" bash "$gate"; then
        printf 'FAIL: expected remote (exit 0) for %s\n' "$label" >&2
        exit 1
    fi
}

expect_local() {
    local label="$1"
    shift
    if env -i PATH="$PATH" "$@" bash "$gate"; then
        printf 'FAIL: expected local (exit 1) for %s\n' "$label" >&2
        exit 1
    fi
}

# SSH session detected via SSH_CONNECTION.
expect_remote "SSH_CONNECTION" SSH_CONNECTION="100.64.0.1 12345 100.64.0.2 22"

# Tern remote session detected via systemd cgroup.
printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/tern-remote.service\n' >"$tmp/cgroup.tern"
expect_remote "tern-remote.service cgroup" \
    PAM_IS_REMOTE_CGROUP_FILE="$tmp/cgroup.tern" \
    PAM_IS_REMOTE_SCREEN_LOCKED="0" \
    WAYLAND_DISPLAY="wayland-1"

# Locked desktop session treated as remote so desk prompts never block.
printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-tern.scope\n' >"$tmp/cgroup.local"
expect_remote "locked screen" \
    PAM_IS_REMOTE_CGROUP_FILE="$tmp/cgroup.local" \
    PAM_IS_REMOTE_SCREEN_LOCKED="1" \
    WAYLAND_DISPLAY="wayland-1"

# True local unlocked desktop session returns exit 1 (allow local Touch ID / U2F).
expect_local "local unlocked desktop" \
    PAM_IS_REMOTE_CGROUP_FILE="$tmp/cgroup.local" \
    PAM_IS_REMOTE_SCREEN_LOCKED="0" \
    WAYLAND_DISPLAY="wayland-1"

printf 'ok: pam-is-remote.test.sh passed\n'
