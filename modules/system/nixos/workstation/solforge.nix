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

  modes = [
    "dark"
    "light"
  ];

  wallpapers =
    family: mode:
    let
      dir = "${themeCfg.source}/wallpapers/${family}-${mode}";
    in
    map (file: "${dir}/${file}") (builtins.attrNames (builtins.readDir dir));

  # hyprctl takes the same expressions as hyprland.lua.
  screens = action: "hyprctl dispatch 'hl.dsp.dpms({ action = \"${action}\" })'";

  lockConfigs = pkgs.linkFarm "solforge-lock" (
    lib.concatMap (
      family:
      map (mode: rec {
        name = "${family}-${mode}.conf";
        path = pkgs.writeText name ''
          $wallpaper = ${builtins.head (wallpapers family mode)}
          source = ${themeCfg.source}/hyprlock/${name}
        '';
      }) modes
    ) themeCfg.families
  );

  # Without a theme it can read, it still locks.
  lock = pkgs.writeShellScript "solforge-lock" ''
    config=${lockConfigs}/$(${pkgs.coreutils}/bin/basename "$(${pkgs.coreutils}/bin/readlink ${lib.escapeShellArg themeCfg.current})").conf
    [ -f "$config" ] || config=${lockConfigs}/${themeCfg.name}-dark.conf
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
        onTheme = [ "desktop-theme" ];
        lock = lib.splitString " " cfg.lockCommand;
        wallpapers = lib.genAttrs themeCfg.families (family: lib.genAttrs modes (wallpapers family));
        videoCodec = if config.my.nixos.nvidia.enable or false then "h264_nvenc" else "libx264";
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
