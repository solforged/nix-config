# Test both sides of a real omp policy change without activating a user profile.
{ pkgs }:
let
  inherit (pkgs) lib;
  python = pkgs.python3.withPackages (ps: [ ps.pyyaml ]);
  settings =
    enable:
    lib.escapeShellArg (
      builtins.toJSON (
        import ../modules/ai/omp/settings.nix {
          inherit lib;
          local = {
            glimmer.enable = false;
            glimmerGguf = { inherit enable; };
            parakeet.enable = false;
          };
        }
      )
    );
in
pkgs.writeShellScriptBin "python3" ''
  export OMP_GGUF_ON=${settings true}
  export OMP_GGUF_OFF=${settings false}
  exec ${python}/bin/python3 "$@"
''
