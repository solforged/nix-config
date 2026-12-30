# NixOS Wayland desktop: Hyprland (UWSM), Dux Shell, Dux Greeter, audio, and Bluetooth.
{
  config,
  hmLib,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.nixos.workstation;
  themeCfg = config.my.theme;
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
      default = "${themeCfg.source}/wallpapers/${themeCfg.name}-dark/1-fucina.png";
      defaultText = lib.literalExpression ''
        "''${config.my.theme.source}/wallpapers/''${config.my.theme.name}-dark/1-fucina.png"
      '';
      description = "Dark-mode desktop wallpaper seeded into Dux Shell and mirrored to Dux Greeter; set null to skip seeding.";
    };

    wallpaperLight = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = "${themeCfg.source}/wallpapers/${themeCfg.name}-light/1-fucina.png";
      defaultText = lib.literalExpression ''
        "''${config.my.theme.source}/wallpapers/''${config.my.theme.name}-light/1-fucina.png"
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
      displayManager = {
        defaultSession = lib.mkDefault "hyprland-uwsm";
        dux-greeter = {
          enable = true;
          compositor.name = "hyprland";
          configHome = host.home;
        };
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
      gnome = {
        # Secret Service provider for desktop apps; auto-unlocked by greetd's login PAM stack.
        gnome-keyring.enable = true;
        # The keyring turns this on by default; 1Password is the only SSH agent here.
        gcr-ssh-agent.enable = false;
      };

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

    hm = {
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

        # UWSM sources this before importing the environment into systemd --user
        # and launching Hyprland, so HM session variables, Wayland toolkit hints,
        # and NVIDIA overrides reach dms.service and graphical apps alike.
        configFile."uwsm/env".text = ''
          . "${config.hm.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh"
          export QT_QPA_PLATFORM="wayland;xcb"
          export GDK_BACKEND="wayland,x11,*"
          export ELECTRON_OZONE_PLATFORM_HINT="auto"
        ''
        + lib.optionalString (config.my.nixos.nvidia.enable or false) ''
          export LIBVA_DRIVER_NAME="nvidia"
          export GBM_BACKEND="nvidia-drm"
          export __GLX_VENDOR_LIBRARY_NAME="nvidia"
        '';
      };

      services.hyprpolkitagent.enable = true;
    };
  };
}
