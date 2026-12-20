{ pkgs }:
let
  inherit (pkgs) lib python3;
  inherit (pkgs.stdenv.hostPlatform) system;
  name = "nix-config-muse";
  version = "0.1.0rc5";
  cuda = system == "x86_64-linux";
  cudaLibraries = lib.makeLibraryPath [
    pkgs.stdenv.cc.cc.lib
    pkgs.zlib
  ];

  # Use this generation's loader, not a store path baked into a mutable ELF
  # that would stop working after garbage collection. Keep the wheel's $ORIGIN.
  workerLauncher = pkgs.writeText "muse-cuda-worker" ''
    #!/bin/sh
    exec "$MUSE_ELF_LOADER" "$0.elf" "$@"
  '';
in
pkgs.writeShellApplication {
  inherit name;
  meta.mainProgram = name;
  runtimeInputs = [ pkgs.coreutils ];
  text =
    if !(cuda || system == "aarch64-darwin") then
      ''
        if [[ ''${1:-} != ready ]]; then
          echo 'Muse requires Apple silicon or x86-64 Linux with NVIDIA CUDA.' >&2
        fi
        exit 1
      ''
    else
      ''
        export XDG_DATA_HOME="''${XDG_DATA_HOME:-$HOME/.local/share}"
        export HF_HUB_DISABLE_TELEMETRY=1
        unset PYTHONHOME PYTHONPATH MUSE_INFERENCE_CATALOG
        python=${python3.interpreter}
        site="$XDG_DATA_HOME/nix-config/muse-${version}-${system}-py${python3.pythonVersion}"
        worker=muse_inference/_native/muse_glimmer_batching_worker

        installed() {
          [[ -s "$1/muse_inference-${version}.dist-info/METADATA" && -x "$1/$worker" ]]
        }

        ${
          if cuda then
            ''
              export MUSE_ELF_LOADER=${pkgs.stdenv.cc.bintools.dynamicLinker}
              export LD_LIBRARY_PATH=/run/opengl-driver/lib:${cudaLibraries}
            ''
          else
            ''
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
            ''
        }

        case ''${1:-} in
          ready) installed "$site"; exit ;;
          setup)
            if ! installed "$site"; then
              # A private --target keeps the interpreter in Nix and avoids
              # replacing another version installed with `uv tool install`.
              mkdir -p "$XDG_DATA_HOME/nix-config"
              stage=$(mktemp -d "$site.XXXXXXXX")
              trap 'rm -rf "$stage"' EXIT
              ${lib.getExe pkgs.uv} pip install --no-config --no-python-downloads --no-build \
                --python "$python" --target "$stage" 'muse-inference==${version}'
              ${lib.optionalString cuda ''
                mv "$stage/$worker" "$stage/$worker.elf"
                install -m755 ${workerLauncher} "$stage/$worker"
              ''}
              mv -T "$stage" "$site"
              trap - EXIT
            fi
            export PYTHONPATH="$site" HF_HUB_OFFLINE=1
            exec "$python" -sP ${./muse/check.py}
            ;;
          serve) export HF_HUB_OFFLINE=1 ;;
          pull)
            if [[ " $* " == *' --remove '* || " $* " == *' --list '* ]]; then export HF_HUB_OFFLINE=1; fi
            ;;
          *) echo 'Usage: ${name} {ready|setup|pull|serve} [args...]' >&2; exit 2 ;;
        esac

        if ! installed "$site"; then
          echo "Muse ${version} is not installed. Run 'models pull glimmer'." >&2
          exit 1
        fi
        export PYTHONPATH="$site" UV_OFFLINE=1
        exec "$python" -sP -m muse_inference "$@"
      '';
}
