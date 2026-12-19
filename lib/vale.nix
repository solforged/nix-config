{
  pkgs,
  lib ? pkgs.lib,
}:
let
  llmticsSrc = lib.fileset.toSource {
    root = ../styles/LLMTics;
    fileset = lib.fileset.fileFilter (f: f.hasExt "yml") ../styles/LLMTics;
  };

  # Laid out like nixpkgs `valeStyles` so it composes with
  # `vale.withStyles (s: [ s.proselint style ])`.
  style = pkgs.runCommand "vale-style-llmtics" { } ''
    mkdir -p "$out/share/vale/styles"
    cp -R ${llmticsSrc} "$out/share/vale/styles/LLMTics"
  '';
in
{
  inherit style;
  vale = pkgs.vale.withStyles (_: [ style ]);
}
