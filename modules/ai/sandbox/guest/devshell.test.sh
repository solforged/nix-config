#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
hook="$script_dir/devshell-hook.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

layout="$tmp/layout"
state="$tmp/state"
mkdir -p "$layout" "$state"

# 1. Cold repo: hook waits for an in-flight background build and loads the published snapshot.
(
    sleep 0.3
    cat >"$layout/temenos-env.sh" <<'EOF'
# temenos-devshell-gen: 100
export TEMENOS_DEVSHELL_GEN='100'
export FOO_TOOL='v1'
EOF
    rm -f "$state/refresh.pid"
) &
bg_pid=$!
printf '%s\n' "$bg_pid" >"$state/refresh.pid"

out_bash="$(
    TEMENOS_DEVSHELL_DIR="$layout" \
        TEMENOS_DEVSHELL_STATE="$state" \
        BASH_ENV="$hook" \
        bash -c 'printf "%s:%s" "$TEMENOS_DEVSHELL_GEN" "$FOO_TOOL"' 2>/dev/null
)"
wait "$bg_pid"
if [ "$out_bash" != "100:v1" ]; then
    echo "FAIL cold bash load: expected 100:v1, got $out_bash" >&2
    exit 1
fi

# 2. Refreshed snapshot: a running session with gen=100 picks up gen=200 automatically.
cat >"$layout/temenos-env.sh" <<'EOF'
# temenos-devshell-gen: 200
export TEMENOS_DEVSHELL_GEN='200'
export FOO_TOOL='v2'
EOF

out_refresh="$(
    TEMENOS_DEVSHELL_DIR="$layout" \
        TEMENOS_DEVSHELL_STATE="$state" \
        TEMENOS_DEVSHELL_GEN="100" \
        FOO_TOOL="v1" \
        BASH_ENV="$hook" \
        bash -c 'printf "%s:%s" "$TEMENOS_DEVSHELL_GEN" "$FOO_TOOL"'
)"
if [ "$out_refresh" != "200:v2" ]; then
    echo "FAIL refreshed bash load: expected 200:v2, got $out_refresh" >&2
    exit 1
fi

# 3. Recursion guard prevents loading inside the refresher itself.
out_guard="$(
    TEMENOS_IN_DEVSHELL_REFRESH=1 \
        TEMENOS_DEVSHELL_DIR="$layout" \
        TEMENOS_DEVSHELL_STATE="$state" \
        BASH_ENV="$hook" \
        bash -c 'printf "%s" "${FOO_TOOL:-unset}"'
)"
if [ "$out_guard" != "unset" ]; then
    echo "FAIL recursion guard: expected unset, got $out_guard" >&2
    exit 1
fi

# 4. Also works cleanly when sourced from zsh if zsh is installed.
if command -v zsh >/dev/null 2>&1; then
    out_zsh="$(
        TEMENOS_DEVSHELL_DIR="$layout" \
            TEMENOS_DEVSHELL_STATE="$state" \
            zsh -f -c ". '$hook'; printf '%s:%s' \"\$TEMENOS_DEVSHELL_GEN\" \"\$FOO_TOOL\""
    )"
    if [ "$out_zsh" != "200:v2" ]; then
        echo "FAIL zsh load: expected 200:v2, got $out_zsh" >&2
        exit 1
    fi
fi

echo "devshell hook tests passed"
