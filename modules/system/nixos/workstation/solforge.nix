# Solforge Shell and lock screen, built from the solforge-theme source tree.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.nixos.workstation;
  themeCfg = config.my.theme;

  shell = pkgs.callPackage "${themeCfg.source}/shell/package.nix" { };

  wallpapers =
    mode:
    let
      dir = "${themeCfg.source}/wallpapers/${themeCfg.name}-${mode}";
    in
    map (file: "${dir}/${file}") (builtins.attrNames (builtins.readDir dir));

  # hyprctl takes the same expressions as hyprland.lua.
  screens = action: "hyprctl dispatch 'hl.dsp.dpms({ action = \"${action}\" })'";

  lockConfig =
    mode:
    pkgs.writeText "solforge-lock-${mode}.conf" ''
      $wallpaper = ${builtins.head (wallpapers mode)}
      source = ${themeCfg.source}/hyprlock/${themeCfg.name}-${mode}.conf
    '';

  # For what does not follow the color-scheme preference by itself.
  applyMode = pkgs.writeShellScript "solforge-mode" ''
    hyprctl eval "solforge_set_mode(\"$1\")" || failed=1
    [ "$1" = light ] && gtk=Adwaita || gtk=Adwaita-dark
    ${lib.getExe pkgs.dconf} write /org/gnome/desktop/interface/gtk-theme "'$gtk'" || failed=1
    exit "''${failed:-0}"
  '';

  # Dux wrote 'default' for light. Anything unreadable locks in dark.
  lock = pkgs.writeShellScript "solforge-lock" ''
    case "$(${lib.getExe pkgs.dconf} read /org/gnome/desktop/interface/color-scheme)" in
      "'default'" | "'prefer-light'") config=${lockConfig "light"} ;;
      *) config=${lockConfig "dark"} ;;
    esac
    exec ${lib.getExe pkgs.hyprlock} --config "$config"
  '';

  loginctl = "${config.systemd.package}/bin/loginctl";

  # Not after a crash, when the screen is still locked.
  unlocked = pkgs.writeShellScript "solforge-unlocked" ''
    [ "$SERVICE_RESULT" != success ] || ${loginctl} unlock-session
  '';
in
{
  config = lib.mkIf (cfg.enable && cfg.shell == "solforge") {
    # hyprlock talks to the fingerprint reader itself; through PAM the password would
    # have to wait for a finger.
    security.pam.services.hyprlock.fprintAuth = false;

    hm = {
      home.packages = [ shell ];

      xdg.configFile."solforge-shell/config.json".text = builtins.toJSON {
        family = themeCfg.name;
        repo = config.my.nh.flake;
        onMode = [ applyMode ];
        lock = lib.splitString " " cfg.lockCommand;
        wallpapers = lib.genAttrs [ "dark" "light" ] wallpapers;
        declaredScale = if cfg.monitorScale == "auto" then 0 else cfg.monitorScale;
      };

      services.hypridle.settings = {
        # On `loginctl lock-session`.
        general.lock_cmd = cfg.lockCommand;
        # Seconds without input. Playing video and Keep Awake hold it off.
        listener = [
          {
            timeout = 590;
            on-timeout = "notify-send --app-name=Solforge --transient --expire-time=10000 'Locking in 10 seconds' 'Move the mouse or press a key to stay.'";
          }
          {
            timeout = 600;
            on-timeout = cfg.lockCommand;
          }
          {
            timeout = 900;
            on-timeout = screens "disable";
            on-resume = screens "enable";
          }
        ];
      };

      systemd.user.services = {
        solforge-shell = {
          Unit = {
            Description = "Solforge desktop shell";
            PartOf = [ "graphical-session.target" ];
            After = [ "graphical-session.target" ];
            Requisite = [ "graphical-session.target" ];
          };
          Service = {
            ExecStart = lib.getExe shell;
            Restart = "on-failure";
            RestartSec = 1;
          };
          Install.WantedBy = [ "graphical-session.target" ];
        };

        # A service of its own, so restarting a shell cannot take the lock down with it.
        # After a crash it comes back still locked (allow_session_lock_restore).
        solforge-lock = {
          Unit = {
            Description = "Solforge lock screen";
            PartOf = [ "graphical-session.target" ];
            # Never replace a lock screen that is up.
            X-SwitchMethod = "keep-old";
          };
          Service = {
            ExecStart = lock;
            # Announce both ends to the session, for apps that lock themselves with it.
            ExecStartPost = "-${loginctl} lock-session";
            ExecStopPost = "-${unlocked}";
            Restart = "on-failure";
            RestartSec = "200ms";
          };
        };
      };
    };
  };
}
