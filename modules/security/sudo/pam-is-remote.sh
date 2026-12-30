#!/usr/bin/env bash
# Exit 0 when the calling Linux PAM session is remote (SSH or Tern remote) or
# screen-locked; exit 1 for a true local unlocked interactive console.
# Used by pam_exec `[success=N default=ignore]` to skip local-only fingerprint
# and YubiKey PAM modules on NixOS so remote sudo sessions jump straight to
# pam_rssh (Bulla) without hanging on unreachable desk prompts.
#
# Note: sudo-rs strips DISPLAY/WAYLAND_DISPLAY/XDG_VTNR before invoking PAM,
# so never treat an empty display environment as remote. Rely on kernel/logind
# session metadata, cgroups, and ancestor processes instead.
set -euo pipefail

# 1. OpenSSH environment or PAM remote-host metadata.
if [ -n "${SSH_CONNECTION:-}" ] || [ -n "${SSH_TTY:-}" ] || [ -n "${PAM_RHOST:-}" ]; then
    exit 0
fi

# 2. Cgroup check (always preserved across sudo-rs): detect tern-remote or sshd.
cgroup_file="${PAM_IS_REMOTE_CGROUP_FILE:-/proc/self/cgroup}"
if [ -r "$cgroup_file" ]; then
    if grep -Eq 'tern-remote\.service|sshd\.service' "$cgroup_file"; then
        exit 0
    fi
fi

# 3. systemd-logind session metadata (REMOTE=1 for sshd logins).
session_file="${PAM_IS_REMOTE_SESSION_FILE:-}"
if [ -z "$session_file" ] && [ -r /proc/self/sessionid ]; then
    sid="$(cat /proc/self/sessionid 2>/dev/null || true)"
    if [ -n "$sid" ] && [ -r "/run/systemd/sessions/$sid" ]; then
        session_file="/run/systemd/sessions/$sid"
    fi
fi
if [ -n "$session_file" ] && [ -r "$session_file" ]; then
    if grep -Eq '^REMOTE=1$' "$session_file"; then
        exit 0
    fi
fi

# 4. Ancestor process check for sshd or tern remote serve.
if [ -z "${PAM_IS_REMOTE_SKIP_ANCESTORS:-}" ] && command -v ps >/dev/null 2>&1; then
    pid="$$"
    depth=0
    while [ "$pid" -gt 1 ] && [ "$depth" -lt 32 ]; do
        cmd="$(ps -o args= -p "$pid" 2>/dev/null || true)"
        case "$cmd" in
            *"tern remote serve"* | *"/sshd"* | *"sshd:"* | *"sshd-session"*)
                exit 0
                ;;
        esac
        ppid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d '[:space:]' || true)"
        [ -n "$ppid" ] && [ "$ppid" != "$pid" ] || break
        pid="$ppid"
        depth=$((depth + 1))
    done
fi

# 5. Locked desktop session check (hyprlock).
if [ -n "${PAM_IS_REMOTE_SCREEN_LOCKED:-}" ]; then
    [ "$PAM_IS_REMOTE_SCREEN_LOCKED" = "1" ] && exit 0
    exit 1
fi

if command -v pgrep >/dev/null 2>&1 && pgrep -x hyprlock >/dev/null 2>&1; then
    exit 0
fi

exit 1
