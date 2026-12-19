# Custom packages overlay applied to every host via modules/base/nixpkgs.nix.
final: _prev:
let
  prose = import ../lib/vale.nix { pkgs = final; };
in
{
  nix-config-vale = prose.vale;
  vale-style-llmtics = prose.style;
}
