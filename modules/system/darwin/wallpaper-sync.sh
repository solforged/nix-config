#!/usr/bin/env bash
# Pack the rendered light/dark PNG plates into appearance-linked HEICs and
# seed the active wallpaper once. Expects RENDERED_DIR, WALLPAPERS_DIR,
# SWIFT_HELPER, SEED_KEY (empty to skip seeding), and DESKTOPPR.
set -euo pipefail

stamp="$RENDERED_DIR:$SWIFT_HELPER"

mkdir -p "$WALLPAPERS_DIR"

need_build=0
if [ ! -f "$WALLPAPERS_DIR/.stamp" ] || [ "$(cat "$WALLPAPERS_DIR/.stamp")" != "$stamp" ]; then
    need_build=1
else
    while IFS= read -r slug; do
        if [ ! -f "$WALLPAPERS_DIR/$slug.heic" ]; then
            need_build=1
            break
        fi
    done <"$RENDERED_DIR/plates.txt"
fi

if [ "$need_build" -eq 1 ]; then
    # /usr/bin/swift always exists as an xcode-select stub; xcrun only
    # finds a real swift once the Command Line Tools are installed.
    if ! /usr/bin/xcrun --find swift >/dev/null 2>&1; then
        echo "error: swift (Xcode Command Line Tools) is required to build dynamic HEIC wallpapers" >&2
        exit 1
    fi

    stage="$(mktemp -d "$WALLPAPERS_DIR/.stage.XXXXXX")"
    trap 'rm -rf "$stage"' EXIT

    swift_args=()
    slugs=()
    while IFS= read -r slug; do
        slugs+=("$slug")
        swift_args+=(
            "$RENDERED_DIR/$slug-light.png"
            "$RENDERED_DIR/$slug-dark.png"
            "$stage/$slug.heic"
        )
    done <"$RENDERED_DIR/plates.txt"

    /usr/bin/swift "$SWIFT_HELPER" "${swift_args[@]}"

    for slug in "${slugs[@]}"; do
        mv -f "$stage/$slug.heic" "$WALLPAPERS_DIR/$slug.heic"
    done
    printf '%s\n' "$stamp" >"$stage/.stamp"
    mv -f "$stage/.stamp" "$WALLPAPERS_DIR/.stamp"
fi

if [ -n "$SEED_KEY" ]; then
    if [ ! -f "$WALLPAPERS_DIR/.seeded" ] || [ "$(cat "$WALLPAPERS_DIR/.seeded")" != "$SEED_KEY" ]; then
        "$DESKTOPPR" "$WALLPAPERS_DIR/$SEED_KEY.heic"
        printf '%s\n' "$SEED_KEY" >"$WALLPAPERS_DIR/.seeded"
    fi
fi
