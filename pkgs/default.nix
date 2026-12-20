# Custom packages overlay applied to every host via modules/base/nixpkgs.nix.
final: _prev:
let
  prose = import ../lib/vale.nix { pkgs = final; };
in
{
  nix-config-fnox = final.callPackage ./fnox.nix { };
  nix-config-ovnfs = final.callPackage ./ovnfs.nix { };
  nix-config-tern = final.callPackage ./tern.nix { };
  nix-config-vale = prose.vale;
  vale-style-llmtics = prose.style;
}
