{
  description = "Personal Nix fleet configuration (nix-darwin + NixOS)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    determinate.url = "https://flakehub.com/f/DeterminateSystems/determinate/3";

    nix-homebrew.url = "github:zhaofengli/nix-homebrew";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    microvm = {
      url = "github:microvm-nix/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Orrery and Solforge themes, backgrounds, and desktop shell, used as a source tree.
    solforge-theme = {
      url = "github:solforged/solforge-theme";
      flake = false;
    };

    # Do not override nixpkgs: following our nixpkgs invalidates cache.numtide.com hits.
    llm-agents.url = "github:numtide/llm-agents.nix";

    # Prebuilt upstream release binaries; updates by moving the nix-release branch.
    omp.url = "github:can1357/oh-my-pi/nix-release";

    nota = {
      url = "github:solforged/nota";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    periplus = {
      url = "github:solforged/periplus";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    titulus = {
      url = "github:solforged/titulus";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    bulla = {
      url = "github:solforged/bulla";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ self, nixpkgs, ... }:
    let
      inherit (nixpkgs) lib;
      hosts = lib.mapAttrs (import ./lib/mkHost.nix { inherit lib; }) (import ./hosts);
      mkSystem = import ./lib/mkSystem.nix { inherit inputs; };
      overlay = import ./pkgs;

      supportedSystems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: lib.genAttrs supportedSystems (system: f nixpkgs.legacyPackages.${system});
      perSystem = forAllSystems (
        pkgs:
        let
          prose = import ./lib/vale.nix { inherit pkgs; };
          dev = import ./lib/dev.nix {
            inherit
              self
              nixpkgs
              pkgs
              prose
              ;
            inherit (inputs) nota;
          };
        in
        {
          inherit prose dev;
        }
      );

      hostsByPlatform = platform: lib.filterAttrs (_: host: host.platform == platform) hosts;
    in
    {
      overlays.default = overlay;

      darwinConfigurations = lib.mapAttrs mkSystem (hostsByPlatform "darwin");
      nixosConfigurations = lib.mapAttrs mkSystem (hostsByPlatform "nixos");

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);

      # Vale with the LLMTics style; other repos can add it to their devShell
      # and opt in with `BasedOnStyles = LLMTics` in .vale.ini.
      packages = lib.mapAttrs (
        system: s:
        let
          # The sandbox differs only by the platform, user, and home directory of its host.
          sandboxArgs = {
            inherit inputs lib;
            host = lib.findFirst (host: host.system == system) null (lib.attrValues hosts);
          };
        in
        {
          inherit (s.prose) vale;
          vale-style-llmtics = s.prose.style;
          fleet-manual = import ./lib/manual.nix {
            inherit self;
            pkgs = nixpkgs.legacyPackages.${system};
          };
          temenos-guest = (import ./modules/ai/sandbox/guest.nix sandboxArgs).bundle;
          temenos-home = import ./modules/ai/sandbox/home.nix sandboxArgs;
        }
        // lib.optionalAttrs (system == "x86_64-linux") {
          installer-iso = import ./lib/installer-iso.nix {
            inherit inputs self system;
          };
        }
      ) perSystem;

      devShells = lib.mapAttrs (_: s: {
        default = s.dev.devShell;
      }) perSystem;

      checks = lib.mapAttrs (_: s: s.dev.checks) perSystem;

      apps = lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (system: {
        provision = {
          type = "app";
          program = lib.getExe (
            import ./lib/provision.nix {
              inherit self;
              pkgs = nixpkgs.legacyPackages.${system};
              disko = inputs.disko.packages.${system}.disko;
            }
          );
        };
      });

      templates = {
        python = {
          path = ./templates/python;
          description = "Python project devShell (Python, uv, ruff, and ty)";
        };
        node = {
          path = ./templates/node;
          description = "Node.js project devShell (Node.js, pnpm, and oxlint)";
        };
        bun = {
          path = ./templates/bun;
          description = "Bun project devShell (Bun and oxlint)";
        };
        rust = {
          path = ./templates/rust;
          description = "Rust project devShell (rustc, cargo, clippy, rustfmt, and rust-analyzer)";
        };
      };
    };
}
