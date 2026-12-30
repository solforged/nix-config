#!/usr/bin/env bash
# LAN-only sshd listener used by nineveh to pull staged restore data.
# Runs as the logged-in user and binds only the current default-route IPv4
# address; rebinds if that address changes.
set -euo pipefail

: "${LAN_RESTORE_PORT:?}"
: "${LAN_RESTORE_CONFIG:?}"
: "${LAN_RESTORE_HOST_KEY:?}"
: "${LAN_RESTORE_AUTHORIZED_KEYS:?}"

if [ ! -f "$LAN_RESTORE_HOST_KEY" ]; then
    /usr/bin/ssh-keygen -q -t ed25519 -N "" \
        -C "nix-config-lan-restore $(/bin/hostname -s)" \
        -f "$LAN_RESTORE_HOST_KEY"
    /bin/chmod 600 "$LAN_RESTORE_HOST_KEY"
    /bin/chmod 644 "$LAN_RESTORE_HOST_KEY.pub"
fi

if [ ! -f "$LAN_RESTORE_AUTHORIZED_KEYS" ]; then
    (
        umask 077
        : >"$LAN_RESTORE_AUTHORIZED_KEYS"
    )
fi

lan_ip() {
    local iface ip
    for iface in $(/sbin/ifconfig -l); do
        case "$iface" in
            en*) ;;
            *) continue ;;
        esac
        ip=$(/usr/sbin/ipconfig getifaddr "$iface" 2>/dev/null || true)
        case "$ip" in
            "" | 169.254.*) continue ;;
        esac
        printf '%s\n' "$ip"
        return 0
    done
    return 1
}

child=""
cleanup() {
    if [ -n "$child" ]; then
        /bin/kill "$child" 2>/dev/null || true
        wait "$child" 2>/dev/null || true
    fi
}
trap cleanup EXIT

while true; do
    ip=$(lan_ip || true)
    if [ -z "$ip" ]; then
        /bin/sleep 10
        continue
    fi
    echo "lan-restore-sshd: listening on $ip:$LAN_RESTORE_PORT"
    /usr/sbin/sshd -D -e -f "$LAN_RESTORE_CONFIG" -o "ListenAddress=$ip" &
    child=$!
    while /bin/kill -0 "$child" 2>/dev/null; do
        /bin/sleep 15
        new_ip=$(lan_ip || true)
        if [ -n "$new_ip" ] && [ "$new_ip" != "$ip" ]; then
            echo "lan-restore-sshd: LAN address changed ($ip -> $new_ip), rebinding"
            /bin/kill "$child" 2>/dev/null || true
            wait "$child" 2>/dev/null || true
            child=""
            break
        fi
    done
    child=""
    /bin/sleep 2
done
