{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai.vale;
  hmCfg = config.home-manager.users.${host.user};
in
{
  options.my.ai.vale = {
    enable = lib.mkEnableOption "global Vale prose linter and LLMTics style rules";
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${host.user} = {
      home = {
        packages = [ pkgs.vale ];
        sessionVariables.VALE_STYLES_PATH = "${hmCfg.xdg.dataHome}/vale/styles";
      };

      xdg.dataFile."vale/styles/LLMTics" = {
        source = "${pkgs.vale-style-llmtics}/share/vale/styles/LLMTics";
        recursive = true;
      };
    };
  };
}
