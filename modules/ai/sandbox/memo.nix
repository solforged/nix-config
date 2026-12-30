# The memory wiki's `memo`, with the linters and rules it checks pages with.
{
  inputs,
  lib,
  pkgs,
}:
let
  prose = import ../../../lib/vale.nix { inherit pkgs; };
in
pkgs.symlinkJoin {
  name = "temenos-memo";
  paths = [ inputs.memory-wiki.packages.${pkgs.stdenv.hostPlatform.system}.default ];
  nativeBuildInputs = [ pkgs.makeWrapper ];
  postBuild = ''
    wrapProgram "$out/bin/memo" \
      --suffix PATH : ${
        lib.escapeShellArg (
          lib.makeBinPath [
            prose.vale
            pkgs.rumdl
            pkgs.typos
          ]
        )
      } \
      --set-default MEMO_RUMDL_CONFIG ${lib.escapeShellArg "${../memory/rumdl.toml}"} \
      --set-default MEMO_VALE_CONFIG ${lib.escapeShellArg "${../memory/vale.ini}"} \
      --set-default MEMO_TYPOS_CONFIG ${lib.escapeShellArg "${../../../.typos.toml}"}
  '';
  meta.mainProgram = "memo";
}
