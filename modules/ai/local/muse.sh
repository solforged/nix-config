#!/usr/bin/env bash
# Muse runtime launcher: ready, setup, pull, or serve against a pinned
# muse-inference install. Expects the MUSE_* variables from runtimeEnv in
# modules/ai/local/muse.nix (CUDA-only ones are set on CUDA hosts).
set -euo pipefail

if [[ $MUSE_SUPPORTED != 1 ]]; then
    if [[ ${1:-} != ready ]]; then
        echo 'Muse requires Apple silicon or x86-64 Linux with NVIDIA CUDA.' >&2
    fi
    exit 1
fi

export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export HF_HUB_DISABLE_TELEMETRY=1
unset PYTHONHOME PYTHONPATH MUSE_INFERENCE_CATALOG
python=$MUSE_PYTHON
site="$XDG_DATA_HOME/nix-config/muse-$MUSE_VERSION-$MUSE_SYSTEM-py$MUSE_PYTHON_VERSION"
worker=muse_inference/_native/muse_glimmer_batching_worker

installed() {
    [[ -s "$1/muse_inference-$MUSE_VERSION.dist-info/METADATA" && -x "$1/$worker" ]]
}

if [[ $MUSE_CUDA == 1 ]]; then
    export LD_LIBRARY_PATH="/run/opengl-driver/lib:$MUSE_CUDA_LIBRARIES"
else
    # Reuse an existing pinned uv tool without modifying its environment.
    tool="$XDG_DATA_HOME/uv/tools/muse-inference"
    if [[ -x "$tool/bin/python" && "$HOME/.local/bin/muse-inference" -ef "$tool/bin/muse-inference" ]]; then
        for dir in "$tool"/lib/python*/site-packages; do
            if installed "$dir"; then
                python="$tool/bin/python"
                site=$dir
                break
            fi
        done
    fi
fi

case ${1:-} in
    ready)
        installed "$site"
        exit
        ;;
    setup)
        if ! installed "$site"; then
            # A private --target keeps the interpreter in Nix and avoids
            # replacing another version installed with `uv tool install`.
            mkdir -p "$XDG_DATA_HOME/nix-config"
            stage=$(mktemp -d "$site.XXXXXXXX")
            trap 'rm -rf "$stage"' EXIT
            "$MUSE_UV" pip install --no-config --no-python-downloads --no-build \
                --python "$python" --target "$stage" "muse-inference==$MUSE_VERSION"
            if [[ $MUSE_CUDA == 1 ]]; then
                mv "$stage/$worker" "$stage/$worker.elf"
                install -m755 "$MUSE_WORKER_LAUNCHER" "$stage/$worker"
            fi
            mv -T "$stage" "$site"
            trap - EXIT
        fi
        export PYTHONPATH="$site" HF_HUB_OFFLINE=1
        exec "$python" -sP "$MUSE_CHECK_PY"
        ;;
    serve) export HF_HUB_OFFLINE=1 ;;
    pull)
        if [[ " $* " == *' --remove '* || " $* " == *' --list '* ]]; then export HF_HUB_OFFLINE=1; fi
        ;;
    *)
        echo "Usage: $MUSE_NAME {ready|setup|pull|serve} [args...]" >&2
        exit 2
        ;;
esac

if ! installed "$site"; then
    echo "Muse $MUSE_VERSION is not installed. Run 'models pull glimmer'." >&2
    exit 1
fi
export PYTHONPATH="$site" UV_OFFLINE=1
exec "$python" -sP -m muse_inference "$@"
