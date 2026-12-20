# Hyprland Lua configuration wiring: generates vars.lua from Nix options and
# loads plain colocated hyprland.lua and summon.lua via Home Manager.
{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.nixos.workstation;
  themeCfg = config.my.theme;
  mono = themeCfg.font.mono;

  dark = builtins.fromTOML (
    builtins.readFile "${themeCfg.source}/palettes/${themeCfg.name}-dark.toml"
  );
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

  # Conditional app-summon roster mirroring macOS skhd bindings.
  summonApps =
    lib.optional config.my.tern.enable {
      name = "tern";
      key = "t";
      classes = [ "so.stencil.tern" ];
      exec = [ "tern" ];
    }
    ++ lib.optional config.my.ghostty.enable {
      name = "ghostty";
      key = "T";
      classes = [
        "com.mitchellh.ghostty"
        "ghostty"
      ];
      exec = [
        "ghostty"
        "xdg-terminal-exec"
      ];
    }
    ++ lib.optional config.my.workstationApps.enable {
      name = "browser";
      key = "b";
      classes = [
        "brave-browser"
        "chromium"
      ];
      exec = [ "brave" ];
    }
    ++ lib.optionals (config.my.workstationApps.enable && config.my.workstationApps.personal) [
      {
        name = "obsidian";
        key = "n";
        classes = [
          "md.obsidian.Obsidian"
          "obsidian"
        ];
        exec = [ "obsidian" ];
      }
      {
        name = "signal";
        key = "c";
        classes = [ "signal" ];
        exec = [ "signal-desktop" ];
      }
    ]
    ++ lib.optional config.my.onePassword.desktop {
      name = "onepassword";
      key = "o";
      classes = [
        "com.onepassword.OnePassword"
        "1password"
      ];
      exec = [ "1password" ];
      bring = true;
    }
    ++ [
      {
        name = "files";
        key = "f";
        classes = [ "org.gnome.Nautilus" ];
        exec = [ "nautilus --new-window" ];
        bring = true;
      }
    ]
    ++ lib.optional config.my.gaming.enable {
      name = "steam";
      key = "s";
      classes = [ "steam" ];
      exec = [ "steam" ];
    };

  varsLua =
    "return "
    + lib.generators.toLua { } {
      monitor_scale = cfg.monitorScale;
      is_nvidia = config.my.nixos.nvidia.enable or false;
      enable_gaming = config.my.gaming.enable;
      active_border = parseGradient dark.hyprland_active_border;
      inactive_border = parseGradient dark.hyprland_inactive_border;
      groupbar = {
        font_family = mono.name;
        text_color = rgb dark.foreground;
        text_color_inactive = rgb dark.muted;
        active = rgb dark.selection;
        inactive = rgb dark.lighter_background;
      };
      terminal_cmd = terminalCmd;
      screenshot_region_cmd = lib.getExe screenshotRegion;
      screenshot_full_cmd = lib.getExe screenshotFull;
      summon_apps = summonApps;
    }
    + "\n";
in
{
  config = lib.mkIf cfg.enable {
    home-manager.users.${host.user}.wayland.windowManager.hyprland = {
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
