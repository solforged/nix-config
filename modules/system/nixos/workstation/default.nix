# NixOS Wayland desktop: Hyprland (UWSM), Dux Shell, Dux Greeter, audio, and Bluetooth.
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
in
{
  imports = [
    ./hyprland.nix
    ./theme.nix
  ];

  options.my.nixos.workstation = {
    enable = lib.mkEnableOption "Hyprland Wayland desktop with Dux Shell and Dux Greeter";

    monitorScale = lib.mkOption {
      type = lib.types.either (lib.types.enum [ "auto" ]) lib.types.numbers.positive;
      default = "auto";
      example = 1.25;
      description = "Hyprland output scale for the catch-all monitor rule; prefer factors that divide the panel resolution evenly.";
    };

    wallpaper = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = "${themeCfg.source}/omarchy/${themeCfg.name}-dark/backgrounds/1-${themeCfg.name}-dark-fucina.png";
      defaultText = lib.literalExpression ''
        "''${config.my.theme.source}/omarchy/''${config.my.theme.name}-dark/backgrounds/1-''${config.my.theme.name}-dark-fucina.png"
      '';
      description = "Dark-mode desktop wallpaper seeded into Dux Shell and mirrored to Dux Greeter; set null to skip seeding.";
    };

    wallpaperLight = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = "${themeCfg.source}/omarchy/${themeCfg.name}-light/backgrounds/1-${themeCfg.name}-light-fucina.png";
      defaultText = lib.literalExpression ''
        "''${config.my.theme.source}/omarchy/''${config.my.theme.name}-light/backgrounds/1-''${config.my.theme.name}-light-fucina.png"
      '';
      description = "Light-mode desktop wallpaper seeded into Dux Shell and mirrored to Dux Greeter; set null to skip light seeding.";
    };
  };

  config = lib.mkIf cfg.enable {
    programs = {
      hyprland = {
        enable = true;
        withUWSM = true;
        xwayland.enable = true;
      };

      # UWSM activates graphical-session.target, which brings up dms.service.
      dux-shell = {
        enable = true;
        systemd = {
          enable = true;
          target = "graphical-session.target";
        };
      };
    };

    services = {
      displayManager.dux-greeter = {
        enable = true;
        compositor.name = "hyprland";
        configHome = host.home;
      };

      pulseaudio.enable = false;
      pipewire = {
        enable = true;
        alsa = {
          enable = true;
          support32Bit = true;
        };
        pulse.enable = true;
      };

      blueman.enable = true;
      # Trash, removable media, and MTP support for Nautilus.
      gvfs.enable = true;
      # Secret Service provider for desktop apps; auto-unlocked by greetd's login PAM stack.
      gnome.gnome-keyring.enable = true;

      # Let the desktop user toggle Tailscale and exit nodes without sudo.
      tailscale.extraSetFlags = lib.mkIf (config.my.tailscale.mode == "daemon") [
        "--operator=${host.user}"
      ];
    };

    hardware.bluetooth = {
      enable = true;
      powerOnBoot = true;
    };

    # polkit drops registered agents on restart (such as rebuilds touching PAM
    # or polkit rules), and hyprpolkitagent does not re-register. `+` escapes
    # polkit's sandbox to reach /run/user; `-` ignores boot before the user
    # manager is running.
    systemd.services.polkit.serviceConfig.ExecStartPost = [
      "-+${config.systemd.package}/bin/systemctl --user --machine=${host.user}@.host --no-block try-restart hyprpolkitagent.service"
    ];

    environment.sessionVariables.NIXOS_OZONE_WL = "1";

    # Expose DDC/CI display I2C buses via udev uaccess for Dux Shell brightness control.
    boot.kernelModules = [ "i2c-dev" ];
    services.udev.packages = [ pkgs.ddcutil ];

    home-manager.users.${host.user} = {
      home = {
        packages = [
          pkgs.grim
          pkgs.hyprpicker
          pkgs.libnotify
          pkgs.nautilus
          pkgs.pavucontrol
          pkgs.playerctl
          pkgs.slurp
          pkgs.wl-clipboard
          pkgs.xdg-terminal-exec
          pkgs.xdg-utils
        ];

        sessionVariables.BROWSER = "brave";

        activation.ensureScreenshotsDir = hmLib.dag.entryAfter [ "writeBoundary" ] ''
          run mkdir -p "${host.home}/Pictures/screenshots"
        '';
      };

      xdg = {
        mimeApps = {
          enable = true;
          defaultApplications = {
            "text/html" = "brave-browser.desktop";
            "x-scheme-handler/http" = "brave-browser.desktop";
            "x-scheme-handler/https" = "brave-browser.desktop";
            "x-scheme-handler/about" = "brave-browser.desktop";
            "x-scheme-handler/unknown" = "brave-browser.desktop";
            "inode/directory" = "org.gnome.Nautilus.desktop";
          };
        };

        # UWSM sources this before launching Hyprland so HM session variables
        # reach graphical apps, not only login shells.
        configFile."uwsm/env".text = ''
          . "${hmCfg.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh"
        '';
      };

      services.hyprpolkitagent.enable = true;
    };
  };
}
