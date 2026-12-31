{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.gaming;
  workstationCfg = config.my.nixos.workstation or { enable = false; };
  monitorScale = workstationCfg.monitorScale or null;

  hasNumericScale =
    workstationCfg.enable
    && (builtins.isFloat monitorScale || builtins.isInt monitorScale)
    && monitorScale != 1;

  # Lutris runs in its own FHS env, so launchers/overlays it invokes need to be
  # present inside that env as well as on the user PATH.
  lutrisPackage = pkgs.lutris.override {
    extraPkgs = p: [
      p.gamemode
      p.gamescope
      p.mangohud
      p.umu-launcher
      p.wineWow64Packages.staging
      p.winetricks
    ];
  };

  gamingVarsLua = "return " + lib.generators.toLua { } { inherit (cfg) workspace; } + "\n";
in
{
  config = lib.mkIf cfg.enable {
    programs = {
      # Also enables hardware.steam-hardware (controller udev rules + uinput),
      # 32-bit graphics, and 32-bit PipeWire ALSA support.
      steam = {
        enable = true;
        # Scales Steam's XWayland UI to match the panel scale when the
        # workstation module sets xwayland.force_zero_scaling = true.
        package = pkgs.steam.override {
          extraEnv = lib.optionalAttrs hasNumericScale {
            STEAM_FORCE_DESKTOPUI_SCALING = toString monitorScale;
          };
        };
        protontricks.enable = true;
        extraCompatPackages = [ pkgs.proton-ge-bin ];
        extraPackages = [
          pkgs.gamemode
          pkgs.gamescope
          pkgs.mangohud
        ];
      };

      gamemode.enable = true;

      # Leave capSysNice off so `gamescope -- %command%` works inside Steam's
      # bubblewrap runtime without capability inheritance failures.
      gamescope.enable = true;
    };

    users.users.${host.user}.extraGroups = [ "gamemode" ];

    hm = {
      home.packages = [
        lutrisPackage
        pkgs.openmw
        pkgs.umu-launcher
        pkgs.wineWow64Packages.staging
        pkgs.winetricks
      ];

      programs.mangohud.enable = true;

      wayland.windowManager.hyprland = lib.mkIf workstationCfg.enable {
        extraLuaFiles = {
          gaming_vars = {
            content = gamingVarsLua;
            autoLoad = false;
          };
          gaming = {
            content = ./hyprland.lua;
            autoLoad = false;
          };
        };
        # Auto-loaded Lua files run before the generated settings; required from
        # extraConfig, the gaming rules still load after workstation's own rules.
        extraConfig = lib.mkAfter ''
          require("gaming")
        '';
      };
    };
  };
}
