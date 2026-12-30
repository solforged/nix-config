# Desktop toolkit settings, fixed Dux theme paths, and Dux Shell config:
# settings.json and the plugin flags are Nix-owned, session.json is seeded once. The login
# screen reads them too, so they are written whichever shell runs.
{
  config,
  lib,
  mkMutableConfig,
  pkgs,
  ...
}:
let
  cfg = config.my.nixos.workstation;
  themeCfg = config.my.theme;

  sans = themeCfg.font.sans;
  mono = themeCfg.font.mono;
  cursorSize = 24;

  # Dux keeps these paths in settings.json and session.json. A store path there
  # dangles after garbage collection and changes with every theme-source bump;
  # the links below follow my.theme.name instead and leave saved picks alone.
  duxThemeDir = "/etc/dux-theme";

  palette = lib.importTOML "${themeCfg.source}/palettes/${themeCfg.name}-dark.toml";

  # Adwaita with gold folders, the same in light and dark.
  icons = pkgs.runCommand "solforge-icons" { } ''
    theme="$out/share/icons/Solforge"
    mkdir -p "$theme/scalable/places"
    cp ${pkgs.writeText "index.theme" ''
      [Icon Theme]
      Name=Solforge
      Inherits=Adwaita,hicolor
      Directories=scalable/places

      [scalable/places]
      Context=Places
      Size=128
      MinSize=8
      MaxSize=512
      Type=Scalable
    ''} "$theme/index.theme"
    cd ${pkgs.adwaita-icon-theme}/share/icons/Adwaita/scalable/places
    for icon in $(grep -l '#438de6' *.svg); do
      sed -e 's/#\(62a0ea\|438de6\)/${palette.brown}/g' \
        -e 's/#\(a4caee\|afd4ff\|c0d5ea\)/${palette.accent}/g' \
        "$icon" > "$theme/scalable/places/$icon"
    done
  '';

  # Widget options sit flat on the entry. An absent option reads its default from
  # BarWidgetDefaults.js (SettingsData.widgetOption), so only the ones that differ
  # are listed.
  widget =
    id: options:
    {
      inherit id;
      enabled = true;
    }
    // options;

  # Keys verified against dux-shell 2.2.0: Common/settings/SettingsSpec.js and
  # DCommon/Common/settings/SharedSettingsSpec.js. Absent bar fields fall back to
  # Dux's defaults, except the first group, whose fallbacks can hide the bar.
  dmsBar = {
    id = "default";
    enabled = true;
    visible = true;
    position = 0; # SettingsData.Position.Top
    screenPreferences = [ "all" ];
    showOnLastDisplay = true;

    leftWidgets = [
      (widget "solforgeWorkspaces" { })
      (widget "focusedWindow" {
        focusedWindowShowAppName = false;
        focusedWindowShowIcon = false;
      })
    ];
    centerWidgets = [
      (widget "clock" { clockDateOrder = "dateFirst"; })
    ];
    rightWidgets = [
      (widget "systemTray" { })
      (widget "solforgeStatus" { })
    ];

    # Flush with the top edge, square, and 34 px tall (Theme.barThickness).
    # spacing = 0 also leaves the border on the bottom edge only.
    spacing = 0;
    attachToScreenEdge = true;
    squareCorners = true;
    innerPadding = -2;
    widgetPadding = 7;

    # Opaque whatever the global popup transparency is, with no widget backgrounds.
    followInterfaceStyle = false;
    transparency = 1.0;
    noBackground = true;
    borderEnabled = true;
    borderOpacity = 0.35;
  };

  # Nix owns these on every switch; everything else stays with the settings app.
  dmsSettingsOverrides = {
    # solforge-theme is the only source of colors, for the shell and for apps.
    currentThemeCategory = "custom";
    currentThemeName = "custom";
    customThemeFile = "${duxThemeDir}/theme.json";
    runDmsMatugenTemplates = false;
    # Dux writes the portal color-scheme on each mode change only while this is on.
    syncModeWithPortal = true;
    # Raw palette steps (Theme.roleColor codes); by default Dux derives its own
    # light surfaces and turns the vellum gray.
    hostSurfaceColor = "s";
    cardSurfaceColor = "sc";
    chipSurfaceColor = "sch";
    chipSurfaceNestedColor = "schh";

    fontFamily = mono.name;
    monoFontFamily = mono.name;
    displayFontFamily = mono.name;

    # cornerRadius is derived: in "fixed" mode only fixedRadius counts and
    # radiusStrength is ignored (SettingsData.qml, Theme.qml fixedRadius).
    interfaceStyle = "classic";
    radiusMode = "fixed";
    fixedRadius = 0;

    # m3ElevationEnabled is the master switch; the rest are per-surface toggles.
    m3ElevationEnabled = false;
    barElevationEnabled = false;
    popoutElevationEnabled = false;
    modalElevationEnabled = false;
    notificationPopupShadowEnabled = false;
    # Despite the name, this outlines every floating surface, blurred or not.
    blurBorderEnabled = true;
    blurBorderColor = "primary";
    blurBorderOpacity = 1.0;
    notificationCompactMode = true;

    dankLauncherV2ShowAppIcons = false;
    dankLauncherV2ShowAppDescriptions = false;
    dankLauncherV2ShowSourceBadges = false;
    dankLauncherV2ShowFooter = false;
    dankLauncherV2BorderEnabled = true;
    dankLauncherV2BorderThickness = 1;
    dankLauncherV2BorderColor = "outline";

    clockFormat = "24h";
    clockDateFormat = "ddd d";

    # Seconds without input. Playing video and Keep Awake hold it off.
    acLockTimeout = 600;
    batteryLockTimeout = 600;
    acMonitorTimeout = 900;
    batteryMonitorTimeout = 900;

    # Dux's defaults, spelled out because Solforge Shell used to run beside it with
    # other values, which stay in the file otherwise.
    osdVolumeEnabled = true;
    customPowerActionLock = "";

    barConfigs = [ dmsBar ];
  }
  // lib.optionalAttrs config.services.fprintd.enable {
    enableFprint = true;
  };

  # Keys verified against dux-shell 2.2.0 SessionSpec.js and SharedSessionSpec.js.
  # No isLightMode (missing loads as dark and Dux owns it from then on) and no
  # coordinates: theme automation waits until the settings app provides a location.
  dmsSessionDefaults = {
    perModeWallpaper = true;
    # Per-mode picks are copied into wallpaperPath only when the mode changes,
    # so the active slot needs seeding too; a fresh session starts in dark.
    wallpaperPath = "${duxThemeDir}/dark/1-fucina.png";
    wallpaperPathDark = "${duxThemeDir}/dark/1-fucina.png";
    wallpaperPathLight = "${duxThemeDir}/light/1-fucina.png";
    themeModeAutoEnabled = true;
    themeModeAutoMode = "location";
  };

  # Dux enables a plugin when plugin_settings.json holds <id>.enabled = true.
  # Only that flag is owned here; a plugin's own settings stay in the file.
  dmsPluginOverrides = lib.mapAttrs (_: _: { enabled = true; }) (
    lib.filterAttrs (_: plugin: plugin.enable) config.programs.dux-shell.plugins
  );
in
{
  config = lib.mkIf cfg.enable {
    # Text at boot and on the other consoles.
    console.colors = map (color: lib.removePrefix "#" palette.${color}) [
      "background"
      "red"
      "green"
      "yellow"
      "blue"
      "magenta"
      "cyan"
      "foreground"
      "muted"
      "bright_red"
      "bright_green"
      "bright_yellow"
      "bright_blue"
      "bright_magenta"
      "bright_cyan"
      "bright_foreground"
    ];

    # The notes in ~/wiki are set in Inter.
    fonts.packages = [ pkgs.inter ];

    environment.etc = {
      "dux-theme/theme.json".source = "${themeCfg.source}/dux/${themeCfg.name}.json";
      "dux-theme/dark".source = "${themeCfg.source}/wallpapers/${themeCfg.name}-dark";
      "dux-theme/light".source = "${themeCfg.source}/wallpapers/${themeCfg.name}-light";
    };

    hm = {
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

        activation = {
          dmsSettings = mkMutableConfig {
            path = "${config.hm.xdg.configHome}/dms/settings.json";
            format = "json";
            overrides = dmsSettingsOverrides;
            mode = "644";
          };

          dmsPluginSettings = mkMutableConfig {
            path = "${config.hm.xdg.configHome}/dms/plugin_settings.json";
            format = "json";
            overrides = dmsPluginOverrides;
            mode = "644";
          };

          # Seeded once so wallpaper picks, the saved mode, and the location persist.
          dmsSession = mkMutableConfig {
            path = "${config.hm.xdg.stateHome}/dms/session.json";
            format = "json";
            defaults = dmsSessionDefaults;
            mode = "644";
          };
        };
      };

      # No colorScheme or theme: the shell writes color-scheme in
      # org.gnome.desktop.interface, and desktop-theme.nix writes gtk-theme.
      gtk = {
        enable = true;
        iconTheme = {
          name = "Solforge";
          package = icons;
        };
        font = {
          inherit (sans) name;
          size = 11;
        };
      };

      # GTK 3 reads the live theme through these schemas. Programs without a GTK
      # wrapper of their own cannot find them and fall back to light Adwaita.
      xdg.systemDirs.data = [ (pkgs.glib.getSchemaDataDirPath pkgs.gsettings-desktop-schemas) ];

      # The gtk3 platform theme takes its palette from the GTK theme, so Qt apps
      # switch with it; a qt.style would export QT_STYLE_OVERRIDE and pin one mode.
      qt = {
        enable = true;
        platformTheme.name = "gtk3";
      };

      dconf.settings = {
        "org/gnome/desktop/interface" = {
          icon-theme = "Solforge";
          gtk-enable-primary-paste = true;
          monospace-font-name = "${mono.name} 11";
        };
        "org/gnome/desktop/wm/preferences".button-layout = ":";
      };
    };
  };
}
