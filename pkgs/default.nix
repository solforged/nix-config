# Custom packages overlay applied to every host via modules/base/nixpkgs.nix.
final: prev:
let
  prose = import ../lib/vale.nix { pkgs = final; };
in
{
  nix-config-fnox = final.callPackage ./fnox.nix { };
  nix-config-ovnfs = final.callPackage ./ovnfs.nix { };
  nix-config-vale = prose.vale;
  vale-style-llmtics = prose.style;
}
// prev.lib.optionalAttrs (prev.stdenv.hostPlatform.system == "x86_64-linux") {
  nix-config-tern = final.callPackage ./tern.nix { };
}
