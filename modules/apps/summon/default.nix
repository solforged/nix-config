# Caps Lock / F13 app-summon roster shared by the macOS skhd and Hyprland
# leaders, plus the shortcut reference rendered from it.
{
  config,
  host,
  lib,
  ...
}:
let
  cfg = config.my.summon;
  personal = config.my.workstationApps.enable && config.my.workstationApps.personal;

  # Uppercase keys mean Shift. `mac` is the `open -a` target; `linux` holds the
  # Hyprland window classes and launcher candidates.
  roster = [
    {
      enable = config.my.tern.enable;
      name = "tern";
      key = "t";
      label = "Tern";
      mac = if config.my.tern.package != null then "/Applications/Nix Apps/Tern.app" else "Tern";
      linux = {
        classes = [ "so.stencil.tern" ];
        exec = [ "tern" ];
      };
    }
    {
      enable = config.my.workstationApps.enable;
      name = "browser";
      key = "b";
      label = "Brave";
      mac = "Brave Browser";
      linux = {
        classes = [
          "brave-browser"
          "chromium"
        ];
        exec = [ "brave" ];
      };
    }
    {
      enable = personal;
      name = "obsidian";
      key = "n";
      label = "Obsidian";
      mac = "Obsidian";
      linux = {
        classes = [
          "md.obsidian.Obsidian"
          "obsidian"
        ];
        exec = [ "obsidian" ];
      };
    }
    {
      enable = personal;
      name = "signal";
      key = "c";
      label = "Signal";
      mac = "Signal";
      linux = {
        classes = [ "signal" ];
        exec = [ "signal-desktop" ];
      };
    }
    {
      enable = config.my.onePassword.desktop;
      name = "onepassword";
      key = "o";
      label = "1Password";
      mac = "1Password";
      linux = {
        classes = [
          "com.onepassword.OnePassword"
          "1password"
        ];
        exec = [ "1password" ];
        bring = true;
      };
    }
    {
      enable = true;
      name = "files";
      key = "f";
      label = if host.isDarwin then "Finder" else "Files (Nautilus)";
      mac = "Finder";
      linux = {
        classes = [ "org.gnome.Nautilus" ];
        exec = [ "nautilus --new-window" ];
        bring = true;
      };
    }
    {
      enable = config.my.ai.hermes.enable && config.my.ai.hermes.desktop.enable;
      name = "hermes";
      key = "h";
      label = "Hermes";
      mac = "/Applications/Nix Apps/Hermes.app";
      linux = {
        classes = [
          "hermes"
          "Hermes"
        ];
        exec = [ "hermes-desktop" ];
      };
    }
    {
      enable = config.my.ai.pi.roam.enable;
      name = "pi-roam";
      key = "p";
      label = "Pi Roam";
      mac = "Pi Roam";
      linux = {
        classes = [ ];
        exec = [ ];
      };
    }
    {
      enable = config.my.gaming.enable;
      name = "steam";
      key = "s";
      label = "Steam";
      mac = "Steam";
      linux = {
        classes = [ "steam" ];
        exec = [ "steam" ];
      };
    }
  ];

  showKey = shift: key: if key == lib.toLower key then key else shift + lib.toLower key;
in
{
  options.my.summon = {
    enable = lib.mkEnableOption "the app-summon tldr page (set by the platform desktop modules)";

    apps = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      readOnly = true;
      default = lib.filter (app: app.enable) roster;
      defaultText = lib.literalMD "the roster entries enabled on this host";
      description = "App shortcuts bound behind the Caps Lock / F13 leader.";
    };

    reference = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default =
        "Tap Caps Lock (or F13), then:\n\n"
        + lib.concatMapStringsSep "\n\n" (app: "${showKey "⇧" app.key}\t${app.label}") cfg.apps;
      defaultText = lib.literalMD "one line per shortcut in `my.summon.apps`";
      description = "Plain-text shortcut reference shown by the leader's `?` key.";
    };
  };

  config = lib.mkIf cfg.enable {
    hm.xdg.configFile."tealdeer/pages/summon.page.md".text = ''
      # summon

      > App shortcuts on `${host.name}`: tap Caps Lock (or F13), then press a key.

    ''
    + lib.concatMapStringsSep "\n" (app: ''
      - Summon ${app.label}:

      `CapsLock ${showKey "Shift-" app.key}`
    '') cfg.apps
    + ''

      - Show this reference on screen:

      `CapsLock ?`
    '';
  };
}
