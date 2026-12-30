#!/usr/bin/env bash
# Exit 0 when the calling PAM session is remote (SSH or Tern remote) or
# screen-locked; exit 1 for a true local unlocked interactive console.
# Used by pam_exec `[success=N default=ignore]` to skip local-only hardware
# prompts (YubiKey pam_u2f on NixOS, Touch ID pam_tid on macOS) so remote
# sudo sessions never hang waiting on an unreachable desk prompt.
set -euo pipefail

# 1. OpenSSH sessions always carry SSH_CONNECTION or SSH_TTY.
if [ -n "${SSH_CONNECTION:-}" ] || [ -n "${SSH_TTY:-}" ]; then
    exit 0
fi

# 2. Linux: detect tern-remote.service cgroup or locked Hyprland session.
cgroup_file="${PAM_IS_REMOTE_CGROUP_FILE:-/proc/self/cgroup}"
if [ -r "$cgroup_file" ]; then
    if grep -Eq 'tern-remote\.service|sshd\.service' "$cgroup_file"; then
        exit 0
    fi
fi

if [ -n "${PAM_IS_REMOTE_SCREEN_LOCKED:-}" ]; then
    [ "$PAM_IS_REMOTE_SCREEN_LOCKED" = "1" ] && exit 0
    exit 1
fi

if [ "$(uname -s)" = "Linux" ]; then
    if command -v pgrep >/dev/null 2>&1 && pgrep -x hyprlock >/dev/null 2>&1; then
        exit 0
    fi
    # Headless Linux sessions without a local graphical or VT display are remote.
    if [ -z "${WAYLAND_DISPLAY:-}" ] && [ -z "${DISPLAY:-}" ] && [ -z "${XDG_VTNR:-}" ]; then
        exit 0
    fi
    exit 1
fi

# 3. macOS: walk parent process command lines for `tern remote serve` or `sshd`,
#    and treat locked screens as remote so Touch ID never blocks.
if [ "$(uname -s)" = "Darwin" ]; then
    pid="$$"
    depth=0
    while [ "$pid" -gt 1 ] && [ "$depth" -lt 32 ]; do
        cmd="$(ps -o command= -p "$pid" 2>/dev/null || true)"
        case "$cmd" in
            *"tern remote serve"* | *"/sshd"* | *"sshd:"*)
                exit 0
                ;;
        esac
        ppid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d '[:space:]' || true)"
        [ -n "$ppid" ] && [ "$ppid" != "$pid" ] || break
        pid="$ppid"
        depth=$((depth + 1))
    done

    # Check macOS CGSessionScreenIsLocked via python/ioreg if available.
    if command -v ioreg >/dev/null 2>&1; then
        if ioreg -n Root -d1 2>/dev/null | grep -q '"CGSSessionScreenIsLocked" = Yes'; then
            exit 0
        fi
    fi
fi

exit 1
