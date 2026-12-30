{ pkgs }:
let
  llama = pkgs.llama-cpp.override {
    cudaSupport = true;
    inherit (pkgs) cudaPackages;
  };
  repo = "models--AtomicChat--Muse-Glimmer-1.5-30B-Uncensored-GGUF";
  file = "Muse-Glimmer-1.5-30B-Uncensored-Q8_0.gguf";
in
pkgs.writeShellApplication {
  name = "nix-config-llama";
  meta.mainProgram = "nix-config-llama";
  runtimeInputs = [
    pkgs.coreutils
    llama
  ];
  text = ''
    hub="''${HF_HUB_CACHE:-''${HF_HOME:-''${XDG_CACHE_HOME:-$HOME/.cache}/huggingface}/hub}"
    snapshots="$hub/${repo}/snapshots"
    model=""
    for candidate in "$snapshots"/*/${file}; do
      if [[ -s "$candidate" ]]; then
        model="$candidate"
        break
      fi
    done

    case ''${1:-} in
      ready)
        [[ -n "$model" ]]
        ;;
      serve)
        shift
        if [[ -z "$model" ]]; then
          echo "Muse Glimmer 1.5 Uncensored GGUF is not downloaded." >&2
          echo "Run: hf download AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF ${file}" >&2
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
        echo 'Usage: nix-config-llama ready | serve [llama-server options...]' >&2
        exit 2
        ;;
    esac
  '';
}
