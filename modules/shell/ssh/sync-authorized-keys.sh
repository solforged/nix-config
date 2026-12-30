#!/usr/bin/env bash
# Rewrite the nix-config block of ~/.ssh/authorized_keys with the keys listed
# in MANAGED_KEYS (one per line), leaving every line outside the block alone.
# Expects SSH_DIR and MANAGED_KEYS.
set -euo pipefail

auth_keys="$SSH_DIR/authorized_keys"
begin='# BEGIN nix-config managed keys (rewritten on every switch)'
end='# END nix-config managed keys'

install -d -m 700 "$SSH_DIR"
if [ -L "$auth_keys" ]; then
    printf 'error: refusing to modify symlinked %s\n' "$auth_keys" >&2
    exit 1
fi
if [ ! -e "$auth_keys" ]; then
    [ -s "$MANAGED_KEYS" ] || exit 0
    install -m 600 /dev/null "$auth_keys"
fi

tmp=$(mktemp "$auth_keys.XXXXXX")
trap 'rm -f "$tmp"' EXIT

# Drop the old block and bare copies of managed keys, which the earlier
# append-only sync wrote unmarked. Refuse a block whose markers were
# edited rather than guess where it ends.
if ! awk -v begin="$begin" -v end="$end" -v keys="$MANAGED_KEYS" '
    BEGIN { while ((getline key < keys) > 0) if (key != "") managed[key] = 1 }
    $0 == begin { if (inside || seen++) exit 2; inside = 1; next }
    $0 == end { if (!inside) exit 2; inside = 0; next }
    inside || ($0 in managed) { next }
    { print }
    END { if (inside) exit 2 }
' "$auth_keys" >"$tmp"; then
    printf 'error: malformed nix-config block in %s; fix the markers by hand\n' "$auth_keys" >&2
    exit 1
fi
if [ -s "$MANAGED_KEYS" ]; then
    {
        printf '%s\n' "$begin"
        cat "$MANAGED_KEYS"
        printf '%s\n' "$end"
    } >>"$tmp"
fi

chmod 600 "$tmp"
if cmp -s "$tmp" "$auth_keys"; then
    chmod 600 "$auth_keys"
else
    mv -f "$tmp" "$auth_keys"
fi
