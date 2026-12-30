{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai.vale;
in
{
  options.my.ai.vale = {
    enable = lib.mkEnableOption "global Vale prose linter and LLMTics style rules";
  };

  config = lib.mkIf cfg.enable {
    hm = {
      home = {
        packages = [ pkgs.vale ];
        sessionVariables.VALE_STYLES_PATH = "${config.hm.xdg.dataHome}/vale/styles";
      };

      xdg.dataFile."vale/styles/LLMTics" = {
        source = "${pkgs.vale-style-llmtics}/share/vale/styles/LLMTics";
        recursive = true;
      };
    };
  };
}
