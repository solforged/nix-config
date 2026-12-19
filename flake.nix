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

    # Orrery and Solforge themes and backgrounds; data only.
    solforge-theme = {
      url = "github:solforged/solforge-theme";
      flake = false;
    };
  };

  outputs =
    inputs@{ self, nixpkgs, ... }:
    let
      inherit (nixpkgs) lib;
      hosts = import ./hosts;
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
          dev = import ./lib/dev.nix { inherit self pkgs prose; };
        in
        {
          inherit prose dev;
        }
      );

      hostsByPlatform = platform: lib.filterAttrs (_: spec: spec.platform == platform) hosts;
    in
    {
      overlays.default = overlay;

      darwinConfigurations = lib.mapAttrs mkSystem (hostsByPlatform "darwin");
      nixosConfigurations = lib.mapAttrs mkSystem (hostsByPlatform "nixos");

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);

      # Vale with the LLMTics style; other repos can add it to their devShell
      # and opt in with `BasedOnStyles = LLMTics` in .vale.ini.
      packages = lib.mapAttrs (_: s: {
        inherit (s.prose) vale;
        vale-style-llmtics = s.prose.style;
      }) perSystem;

      devShells = lib.mapAttrs (_: s: {
        default = s.dev.devShell;
      }) perSystem;

      checks = lib.mapAttrs (_: s: s.dev.checks) perSystem;
    };
}
