# Builds one host from its validated `host` record (lib/mkHost.nix).
{ inputs }:

name: host:
let
  specialArgs = {
    inherit inputs host;
  };
in
if host.isDarwin then
  inputs.nix-darwin.lib.darwinSystem {
    inherit specialArgs;
    modules = [
      inputs.determinate.darwinModules.default
      inputs.nix-homebrew.darwinModules.nix-homebrew
      inputs.home-manager.darwinModules.home-manager
      ../modules
      ../profiles/identity.nix
      ../modules/system/darwin
      ../hosts/${name}
    ];
  }
else
  inputs.nixpkgs.lib.nixosSystem {
    inherit specialArgs;
    modules = [
      inputs.disko.nixosModules.disko
      inputs.lanzaboote.nixosModules.lanzaboote
      inputs.microvm.nixosModules.host
      inputs.home-manager.nixosModules.home-manager
      ../modules
      ../profiles/identity.nix
      ../modules/system/nixos
      ../hosts/${name}
    ];
  }
