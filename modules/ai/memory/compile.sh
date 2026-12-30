#!/usr/bin/env bash
# Single-host Nota OKF v0.3 compiler: extracts local digests, packs uncompiled
# activity logs and cross-host session digests, drafts wiki updates via omp,
# renders deterministic views, runs `nota check`, and records status for
# `nota reminder` on every host.
set -euo pipefail

export PATH="$PATH:$COMPILE_USER_PROFILE_BIN"
vault="${MEMORY_DIR:-$COMPILE_DATA_DIR}"
state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/nota"
max_bytes="$COMPILE_MAX_BYTES"
model="$COMPILE_MODEL"
run_digest="$COMPILE_DIGEST"
dry_run=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)
            dry_run=true
            shift
            ;;
        --no-digest)
            run_digest=false
            shift
            ;;
        --model)
            model="$2"
            shift 2
            ;;
        *)
            echo "usage: nix-config-memory-compile [--dry-run] [--no-digest] [--model <model>]" >&2
            exit 2
            ;;
    esac
done

if [[ ! -d "$vault" ]]; then
    exit 0
fi

export MEMORY_DIR="$vault"
(umask 077 && mkdir -p "$state_dir")

exec 9>"$state_dir/compile.flock"
if ! flock -n 9; then
    echo "nota-compile: another compile run is already active" >&2
    exit 0
fi

tmp_dir=$(mktemp -d)
cleanup() {
    rm -rf "$tmp_dir"
}
trap cleanup EXIT

fail_run() {
    local reason="$1"
    echo "nota-compile: $reason" >&2
    nota compile-finish --fail "$reason" >/dev/null || true
    exit 1
}

if [[ "$run_digest" == true && "$dry_run" == false ]]; then
    nota digest \
        --min-age-secs "$COMPILE_MIN_AGE_SECS" \
        --lookback-days "$COMPILE_LOOKBACK_DAYS" >/dev/null
fi

manifest="$tmp_dir/manifest.json"
packed="$tmp_dir/packed.md"
prompt_file="$tmp_dir/prompt.md"

nota compile-pack \
    --max-bytes "$max_bytes" \
    --manifest-out "$manifest" >"$packed"

if [[ "$dry_run" == true ]]; then
    if [[ ! -s "$packed" ]]; then
        echo "nota-compile dry-run: no uncompiled logs or digests"
    else
        echo "nota-compile dry-run: would compile $(wc -c <"$packed" | tr -d ' ') bytes"
        cat "$manifest"
    fi
    exit 0
fi

if [[ -s "$packed" ]]; then
    {
        cat "$COMPILE_PROMPT"
        printf '\n## Uncompiled logs and session digests\n\n'
        cat "$packed"
    } >"$prompt_file"

    omp_args=(-p --no-session --cwd "$vault")
    if [[ -n "$model" ]]; then
        omp_args+=(--model "$model")
    fi

    if ! omp "${omp_args[@]}" "@$prompt_file"; then
        fail_run "omp invocation failed"
    fi
fi

if ! nota render >/dev/null; then
    fail_run "nota render failed"
fi

check_out="$tmp_dir/check.txt"
if ! nota check >"$check_out" 2>&1; then
    first_err=$(head -n 1 "$check_out" || true)
    fail_run "nota check failed: ${first_err:-see logs}"
fi

nota compile-finish --ok --manifest "$manifest"
