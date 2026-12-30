#!/usr/bin/env bash
# Serve the downloaded GGUF from the Hugging Face cache with llama-server.
# Expects LLAMA_REPO and LLAMA_FILE.
set -euo pipefail

hub="${HF_HUB_CACHE:-${HF_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/huggingface}/hub}"
snapshots="$hub/$LLAMA_REPO/snapshots"
model=""
for candidate in "$snapshots"/*/"$LLAMA_FILE"; do
    if [[ -s "$candidate" ]]; then
        model="$candidate"
        break
    fi
done

case ${1:-} in
    ready)
        [[ -n "$model" ]]
        ;;
    pull)
        exec hf download "$LLAMA_REPO_ID" "$LLAMA_FILE"
        ;;
    remove)
        for candidate in "$snapshots"/*/"$LLAMA_FILE"; do
            [[ -s "$candidate" ]] && rm -f "$candidate"
            rmdir -p --ignore-fail-on-non-empty "$(dirname "$candidate")" 2>/dev/null || true
        done
        ;;
    serve)
        shift
        if [[ -z "$model" ]]; then
            echo "Muse Glimmer 1.5 Uncensored GGUF is not downloaded." >&2
            echo "Run: models pull glimmer" >&2
            exit 1
        fi
        exec llama-server \
            --model "$model" \
            --alias glimmer_1_5_uncensored \
            --gpu-layers 99 \
            --flash-attn on \
            --parallel 1 \
            --jinja \
            "$@"
        ;;
    *)
        echo 'Usage: nix-config-llama ready | pull | remove | serve [llama-server options...]' >&2
        exit 2
        ;;
esac
