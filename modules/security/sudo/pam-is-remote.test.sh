#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
gate="$script_dir/pam-is-remote.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

expect_remote() {
    local label="$1"
    shift
    if ! env -i PATH="$PATH" PAM_IS_REMOTE_SKIP_ANCESTORS=1 "$@" bash "$gate"; then
        printf 'FAIL: expected remote (exit 0) for %s\n' "$label" >&2
        exit 1
    fi
}

expect_local() {
    local label="$1"
    shift
    if env -i PATH="$PATH" PAM_IS_REMOTE_SKIP_ANCESTORS=1 "$@" bash "$gate"; then
        printf 'FAIL: expected local (exit 1) for %s\n' "$label" >&2
        exit 1
    fi
}

printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-tern.scope\n' >"$tmp/cgroup.local"
printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/tern-remote.service\n' >"$tmp/cgroup.tern"
printf 'STATE=active\nREMOTE=0\nTYPE=wayland\n' >"$tmp/session.local"
printf 'STATE=active\nREMOTE=1\nTYPE=tty\nSERVICE=sshd\n' >"$tmp/session.ssh"

# SSH session detected via SSH_CONNECTION.
expect_remote "SSH_CONNECTION" SSH_CONNECTION="100.64.0.1 12345 100.64.0.2 22"

# SSH session detected via systemd-logind REMOTE=1 even after sudo-rs strips env.
expect_remote "logind REMOTE=1" \
    PAM_IS_REMOTE_CGROUP_FILE="$tmp/cgroup.local" \
    PAM_IS_REMOTE_SESSION_FILE="$tmp/session.ssh" \
    PAM_IS_REMOTE_SCREEN_LOCKED="0"

# Tern remote session detected via systemd cgroup.
expect_remote "tern-remote.service cgroup" \
    PAM_IS_REMOTE_CGROUP_FILE="$tmp/cgroup.tern" \
    PAM_IS_REMOTE_SESSION_FILE="$tmp/session.local" \
    PAM_IS_REMOTE_SCREEN_LOCKED="0"

# Locked desktop session treated as remote so desk prompts never block.
expect_remote "locked screen" \
    PAM_IS_REMOTE_CGROUP_FILE="$tmp/cgroup.local" \
    PAM_IS_REMOTE_SESSION_FILE="$tmp/session.local" \
    PAM_IS_REMOTE_SCREEN_LOCKED="1"

# True local unlocked desktop session returns exit 1 even with stripped env
# (sudo-rs resets DISPLAY/WAYLAND_DISPLAY/XDG_VTNR before running pam_exec).
expect_local "local unlocked desktop with stripped env" \
    PAM_IS_REMOTE_CGROUP_FILE="$tmp/cgroup.local" \
    PAM_IS_REMOTE_SESSION_FILE="$tmp/session.local" \
    PAM_IS_REMOTE_SCREEN_LOCKED="0"

printf 'ok: pam-is-remote.test.sh passed\n'
