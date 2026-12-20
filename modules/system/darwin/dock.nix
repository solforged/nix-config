{
  config,
  lib,
  ...
}:
let
  cfg = config.my.darwin.dock;
in
{
  options.my.darwin.dock = {
    enable = lib.mkEnableOption "declarative macOS Dock application tiles";

    apps = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default =
        lib.optionals config.my.workstationApps.enable [ "/Applications/Brave Browser.app" ]
        ++ lib.optionals config.my.tern.enable [
          (
            if config.my.tern.package != null then
              "/Applications/Nix Apps/Tern.app"
            else
              "/Applications/Tern.app"
          )
        ]
        ++ lib.optionals (config.my.ghostty.enable && !config.my.tern.enable) [
          "/Applications/Ghostty.app"
        ]
        ++ lib.optionals (config.my.workstationApps.enable && config.my.workstationApps.personal) [
          "/Applications/Obsidian.app"
        ]
        ++ lib.optionals config.my.onePassword.desktop [ "/Applications/1Password.app" ]
        ++ [ "/System/Applications/System Settings.app" ];
      defaultText = lib.literalExpression "minimal list derived from enabled desktop modules";
      description = "Application bundle paths pinned to the macOS Dock in display order.";
    };
  };

  config = lib.mkIf cfg.enable {
    system.defaults.dock.persistent-apps = map (app: { inherit app; }) cfg.apps;
  };
}
