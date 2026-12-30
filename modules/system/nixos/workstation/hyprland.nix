# Hyprland Lua configuration wiring: generates vars.lua from Nix options and
# loads plain colocated hyprland.lua and summon.lua via Home Manager.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.nixos.workstation;
  themeCfg = config.my.theme;
  mono = themeCfg.font.mono;

  rgb = c: "rgb(${lib.toLower (lib.removePrefix "#" c)})";

  # Hyprland 0.57 Lua config parses strings as single colors; gradients need
  # { colors = { ... }, angle = <deg> }.
  parseGradient =
    spec:
    let
      tokens = lib.filter (t: t != "") (lib.splitString " " spec);
    in
    if builtins.length tokens <= 1 then
      spec
    else
      let
        angleMatch = builtins.match "(-?[0-9]+)deg" (lib.last tokens);
      in
      if angleMatch != null then
        {
          colors = lib.init tokens;
          angle = lib.toInt (builtins.head angleMatch);
        }
      else
        { colors = tokens; };

  # Prefer Tern directly when installed; otherwise honor xdg-terminals.list.
  terminalCmd =
    if config.my.tern.enable && config.my.tern.package != null then
      "uwsm app -- tern"
    else
      "uwsm app -- xdg-terminal-exec";

  screenshotRegion = pkgs.writeShellScriptBin "nix-config-screenshot-region" ''
    set -euo pipefail
    dir="$HOME/Pictures/screenshots"
    mkdir -p "$dir"
    file="$dir/screenshot-$(date +%Y-%m-%d_%H-%M-%S).png"
    geom="$(${lib.getExe pkgs.slurp})" || exit 0
    ${lib.getExe pkgs.grim} -g "$geom" - | tee "$file" | ${lib.getExe' pkgs.wl-clipboard "wl-copy"} --type image/png
    ${lib.getExe pkgs.libnotify} -i "$file" "Screenshot saved" "$file"
  '';

  screenshotFull = pkgs.writeShellScriptBin "nix-config-screenshot-full" ''
    set -euo pipefail
    dir="$HOME/Pictures/screenshots"
    mkdir -p "$dir"
    file="$dir/screenshot-$(date +%Y-%m-%d_%H-%M-%S).png"
    ${lib.getExe pkgs.grim} - | tee "$file" | ${lib.getExe' pkgs.wl-clipboard "wl-copy"} --type image/png
    ${lib.getExe pkgs.libnotify} -i "$file" "Screenshot saved" "$file"
  '';

  # Border and groupbar colors for one theme; hyprland.lua applies them through
  # solforge_set_theme().
  themeColors =
    family: mode:
    let
      p = lib.importTOML "${themeCfg.source}/palettes/${family}-${mode}.toml";
    in
    {
      active_border = parseGradient p.hyprland_active_border;
      inactive_border = parseGradient p.hyprland_inactive_border;
      groupbar = {
        text_color = rgb p.foreground;
        text_color_inactive = rgb p.muted;
        active = rgb p.selection;
        inactive = rgb p.lighter_background;
      };
    };

  summonApps = map (app: app.linux // { inherit (app) name key; }) config.my.summon.apps;

  summonHelpCmd = lib.escapeShellArgs [
    (lib.getExe pkgs.zenity)
    "--info"
    "--no-markup"
    "--title=Summon shortcuts"
    "--text=${config.my.summon.reference}"
  ];

  varsLua =
    "return "
    + lib.generators.toLua { } {
      monitor_scale = cfg.monitorScale;
      enable_gaming = config.my.gaming.enable;
      colors = lib.genAttrs themeCfg.families (
        family:
        lib.genAttrs [
          "dark"
          "light"
        ] (themeColors family)
      );
      theme_name = themeCfg.name;
      theme_link = themeCfg.current;
      groupbar.font_family = mono.name;
      terminal_cmd = terminalCmd;
      inherit (cfg) shell;
      lock_cmd = cfg.lockCommand;
      screenshot_region_cmd = lib.getExe screenshotRegion;
      screenshot_full_cmd = lib.getExe screenshotFull;
      summon_apps = summonApps;
      summon_help_cmd = summonHelpCmd;
    }
    + "\n";
in
{
  config = lib.mkIf cfg.enable {
    my.summon.enable = true;

    hm.wayland.windowManager.hyprland = {
      enable = true;
      configType = "lua";
      package = config.programs.hyprland.package;
      # NixOS programs.hyprland manages xdg-desktop-portal-hyprland.
      portalPackage = null;
      # UWSM owns graphical-session.target and session environment import.
      systemd.enable = false;
      extraLuaFiles = {
        vars = {
          content = varsLua;
          autoLoad = false;
        };
        summon = {
          content = ./summon.lua;
          autoLoad = false;
        };
        workstation = {
          content = ./hyprland.lua;
          autoLoad = true;
        };
      };
    };
  };
}
