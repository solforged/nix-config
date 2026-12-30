{
  description = "Python project devShell (Python, uv, ruff, and ty)";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      systems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShellNoCC {
          packages = [
            pkgs.python3
            pkgs.uv
            pkgs.ruff
            pkgs.ty
          ];

          env = {
            UV_PYTHON = nixpkgs.lib.getExe pkgs.python3;
            UV_PYTHON_DOWNLOADS = "never";
          }
          // nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
            # Compiled packages from PyPI expect these from the system.
            LD_LIBRARY_PATH = nixpkgs.lib.makeLibraryPath [
              pkgs.stdenv.cc.cc
              pkgs.zlib
            ];
          };

          shellHook = ''
            if [ -d "$PWD/.venv/bin" ]; then
              export VIRTUAL_ENV="$PWD/.venv"
              export PATH="$VIRTUAL_ENV/bin:$PATH"
            fi
          '';
        };
      });
    };
}
