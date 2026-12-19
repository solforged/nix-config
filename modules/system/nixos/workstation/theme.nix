# Desktop toolkit theming, Brave color policy, and missing-only Dux Shell seeding.
{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.nixos.workstation;
  themeCfg = config.my.theme;
  hmCfg = config.home-manager.users.${host.user};
  hmLib = inputs.home-manager.lib.hm;
  mkMutableConfig = import ../../../../lib/mkMutableConfig.nix { inherit hmLib lib pkgs; };

  sans = themeCfg.font.sans;
  mono = themeCfg.font.mono;
  cursorSize = 24;

  dark = builtins.fromTOML (
    builtins.readFile "${themeCfg.source}/omarchy/${themeCfg.name}-dark/colors.toml"
  );

  # Keys verified against dux-shell 2.1.2 SharedSettingsSpec.js and SessionSpec.js.
  dmsSettingsDefaults = {
    fontFamily = sans.name;
    monoFontFamily = mono.name;
  };

  dmsSessionDefaults = {
    isLightMode = false;
    perModeWallpaper = cfg.wallpaper != null && cfg.wallpaperLight != null;
  }
  // lib.optionalAttrs (cfg.wallpaper != null) {
    wallpaperPath = "${cfg.wallpaper}";
    wallpaperPathDark = "${cfg.wallpaper}";
  }
  // lib.optionalAttrs (cfg.wallpaperLight != null) {
    wallpaperPathLight = "${cfg.wallpaperLight}";
  };
in
{
  config = lib.mkIf cfg.enable {
    environment.etc."brave/policies/managed/color.json".text = builtins.toJSON {
      BrowserThemeColor = dark.background;
      BrowserColorScheme = "device";
    };

    home-manager.users.${host.user} = {
      home = {
        sessionVariables.HYPRCURSOR_SIZE = cursorSize;

        # Adwaita XCursor at 24px without HYPRCURSOR_THEME so Hyprland shares the theme.
        pointerCursor = {
          enable = true;
          name = "Adwaita";
          package = pkgs.adwaita-icon-theme;
          size = cursorSize;
          gtk.enable = true;
        };

        # Missing-only seeding (overrides = {}) so Dux Shell UI edits persist across switches.
        activation = {
          dmsSettings = mkMutableConfig {
            path = "${hmCfg.xdg.configHome}/dms/settings.json";
            format = "json";
            defaults = dmsSettingsDefaults;
            overrides = { };
            mode = "644";
          };

          dmsSession = mkMutableConfig {
            path = "${hmCfg.xdg.stateHome}/dms/session.json";
            format = "json";
            defaults = dmsSessionDefaults;
            overrides = { };
            mode = "644";
          };
        };
      };

      gtk = {
        enable = true;
        colorScheme = "dark";
        theme.name = "Adwaita-dark";
        iconTheme = {
          name = "Adwaita";
          package = pkgs.adwaita-icon-theme;
        };
        font = {
          inherit (sans) name;
          size = 11;
        };
      };

      # Simple dark Qt defaults matching Dux Shell's recommended gtk3 platform theme.
      qt = {
        enable = true;
        platformTheme.name = "gtk3";
        style.name = "adwaita-dark";
      };

      dconf.settings = {
        "org/gnome/desktop/interface" = {
          color-scheme = "prefer-dark";
          gtk-theme = "Adwaita-dark";
          icon-theme = "Adwaita";
          gtk-enable-primary-paste = true;
          monospace-font-name = "${mono.name} 11";
        };
        "org/gnome/desktop/wm/preferences".button-layout = ":";
      };
    };
  };
}
