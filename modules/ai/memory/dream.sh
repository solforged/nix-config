#!/usr/bin/env bash
# Nightly memory-wiki dream run: optional harvest, then omp over pending
# batches with retry caps. Expects the DREAM_* variables from runtimeEnv
# in modules/ai/memory/default.nix.
set -euo pipefail

export PATH="$PATH:$DREAM_USER_PROFILE_BIN"
vault="${MEMORY_DIR:-$DREAM_DATA_DIR}"
state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/memory-wiki"
retry_file="$state_dir/dream-retries.json"
lock_dir="${TMPDIR:-/tmp}/nix-config-memory-dream.lock"
max_bytes="$DREAM_MAX_BYTES"
max_retries="$DREAM_MAX_RETRIES"
model="$DREAM_MODEL"
dry_run=false
run_harvest="$DREAM_HARVEST"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)
            dry_run=true
            shift
            ;;
        --no-harvest)
            run_harvest=false
            shift
            ;;
        --model)
            model="$2"
            shift 2
            ;;
        *)
            echo "usage: nix-config-memory-dream [--dry-run] [--no-harvest] [--model <model>]" >&2
            exit 2
            ;;
    esac
done

if [[ ! -f "$vault/index.md" ]]; then
    exit 0
fi
export MEMORY_DIR="$vault"
mkdir -p "$state_dir"

acquire_lock() {
    if mkdir "$lock_dir" 2>/dev/null; then
        printf '%s\n' "$$" >"$lock_dir/pid"
        return 0
    fi
    if [[ -f "$lock_dir/pid" ]]; then
        old_pid=$(cat "$lock_dir/pid" 2>/dev/null || true)
        if [[ -n "$old_pid" ]] && ! kill -0 "$old_pid" 2>/dev/null; then
            rm -rf "$lock_dir"
            if mkdir "$lock_dir" 2>/dev/null; then
                printf '%s\n' "$$" >"$lock_dir/pid"
                return 0
            fi
        fi
    fi
    echo "memory-dream: another run is already active" >&2
    return 1
}

acquire_lock || exit 0
tmp_dir=$(mktemp -d)
cleanup() {
    rm -rf "$tmp_dir" "$lock_dir"
}
trap cleanup EXIT

if [[ "$run_harvest" == true && "$dry_run" == false ]]; then
    memo harvest \
        --dir "$vault" \
        --host "$DREAM_HOST_NAME" \
        --lookback "$DREAM_HARVEST_LOOKBACK"
fi

if [[ ! -f "$retry_file" ]]; then
    printf '{}\n' >"$retry_file"
fi

update_retries() {
    local action="$1"
    local manifest="$2"
    local next_json="$tmp_dir/retries.json"
    if [[ "$action" == "clear" ]]; then
        jq --rawfile m "$manifest" '
            ($m | split("\n") | map(select(length > 0))) as $keys
            | reduce $keys[] as $k (.; del(.[$k]))
          ' "$retry_file" >"$next_json"
    else
        jq --rawfile m "$manifest" '
            ($m | split("\n") | map(select(length > 0))) as $keys
            | reduce $keys[] as $k (.; .[$k] = ((.[$k] // 0) + 1))
          ' "$retry_file" >"$next_json"
    fi
    mv "$next_json" "$retry_file"
}

for _pass in 1 2 3; do
    pending_out=$(memo spool list --dir "$vault" --paths-only)
    pending=()
    if [[ -n "$pending_out" ]]; then
        mapfile -t pending <<<"$pending_out"
    fi
    if [[ ${#pending[@]} -eq 0 ]]; then
        echo "memory-dream: no pending spool batches"
        exit 0
    fi

    eligible=()
    skipped_capped=0
    for rel in "${pending[@]}"; do
        tries=$(jq -r --arg k "$rel" '.[$k] // 0' "$retry_file")
        if ((tries >= max_retries)); then
            echo "memory-dream: skipping $rel after $tries failed attempts (fix or prune manually)" >&2
            skipped_capped=$((skipped_capped + 1))
        else
            eligible+=("$rel")
        fi
    done

    if [[ ${#eligible[@]} -eq 0 ]]; then
        echo "memory-dream: $skipped_capped spool batch(es) reached retry cap ($max_retries)" >&2
        exit 1
    fi

    manifest="$tmp_dir/manifest-$_pass.txt"
    digest="$tmp_dir/digest-$_pass.md"
    prompt_file="$tmp_dir/prompt-$_pass.md"

    memo spool render \
        --dir "$vault" \
        --max-bytes "$max_bytes" \
        --manifest-out "$manifest" \
        "${eligible[@]}" >"$digest"

    if [[ ! -s "$manifest" ]]; then
        exit 0
    fi

    if [[ "$dry_run" == true ]]; then
        echo "memory-dream dry-run: would process $(wc -l <"$manifest" | tr -d ' ') batch(es), $(wc -c <"$digest" | tr -d ' ') bytes:"
        cat "$manifest"
        exit 0
    fi

    {
        cat "$DREAM_PROMPT"
        printf '\n## Harvested transcripts\n\n'
        cat "$digest"
    } >"$prompt_file"

    omp_args=(-p --no-session --cwd "$vault")
    if [[ -n "$model" ]]; then
        omp_args+=(--model "$model")
    fi

    if ! omp "${omp_args[@]}" "@$prompt_file"; then
        echo "memory-dream: omp failed; keeping spool batches for retry" >&2
        update_retries bump "$manifest"
        exit 1
    fi

    if ! memo lint --dir "$vault"; then
        echo "memory-dream: memo lint reported errors; keeping spool batches for retry" >&2
        update_retries bump "$manifest"
        exit 1
    fi

    memo spool prune --dir "$vault" --manifest "$manifest"
    update_retries clear "$manifest"
done
