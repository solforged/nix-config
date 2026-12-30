# NixOS Wayland desktop: Hyprland (UWSM), Solforge or Dux Shell, Dux Greeter, audio, and Bluetooth.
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
in
{
  imports = [
    ./desktop-theme.nix
    ./hyprland.nix
    ./solforge.nix
    ./theme.nix
  ];

  options.my.nixos.workstation = {
    enable = lib.mkEnableOption "Hyprland Wayland desktop with a shell and Dux Greeter";

    shell = lib.mkOption {
      type = lib.types.enum [
        "dux"
        "solforge"
      ];
      default = "dux";
      description = ''
        Which shell runs: it draws the bar, menus, notifications, lock screen, and
        wallpaper, answers the volume, brightness, and media keys, keeps the clipboard
        history, and switches between light and dark. The login screen is Dux Greeter
        either way.
      '';
    };

    lockCommand = lib.mkOption {
      type = lib.types.str;
      internal = true;
      readOnly = true;
      default =
        if cfg.shell == "solforge" then
          "systemctl --user start solforge-lock.service"
        else
          "dms ipc call lock lock";
      description = "Command that locks the screen; harmless when it is already locked.";
    };

    monitorScale = lib.mkOption {
      type = lib.types.either (lib.types.enum [ "auto" ]) lib.types.numbers.positive;
      default = "auto";
      example = 1.25;
      description = "Hyprland output scale for the catch-all monitor rule; prefer factors that divide the panel resolution evenly.";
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
        enable = cfg.shell == "dux";
        systemd = {
          enable = true;
          target = "graphical-session.target";
        };

        # Linked into /etc/xdg/quickshell/dms-plugins/<name>, which Dux scans for
        # plugin.json. The name must equal that manifest's id: theme.nix keys the
        # `enabled` flags in plugin_settings.json by it, and the bar lists it.
        plugins = {
          solforgeWorkspaces.src = ./dux-plugins/workspaces;
          solforgeStatus.src = ./dux-plugins/status;
          solforgeMode.src = ./dux-plugins/mode;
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
        # GIO TLS backend for WebKitGTK web views (Tern, omp browser): without it
        # HTTPS pages fail with "TLS support is not available".
        glib-networking.enable = true;
        # Secret Service provider for desktop apps; auto-unlocked by greetd's login PAM stack.
        gnome-keyring.enable = true;
        # The keyring turns this on by default; 1Password is the only SSH agent here.
        gcr-ssh-agent.enable = false;
      };

      # Let the desktop user toggle Tailscale and exit nodes without sudo,
      # keeping local LAN access reachable while an exit node is active.
      tailscale.extraSetFlags = lib.mkIf (config.my.tailscale.mode == "daemon") [
        "--operator=${host.user}"
        "--exit-node-allow-lan-access=true"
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

    # Dux Greeter reads the user's name and picture from it.
    services.accounts-daemon.enable = true;

    # Expose DDC/CI display I2C buses via udev uaccess, so the shell can set brightness.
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
        # and NVIDIA overrides reach the shell and graphical apps alike.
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

      services = {
        hyprpolkitagent.enable = true;

        # Locks before sleep, and holds sleep back until Hyprland confirms the lock.
        # Under Dux Shell, Dux locks when idle and keeps the D-Bus name that apps use to
        # hold that off. hypridle then logs a harmless "No rules configured".
        hypridle = {
          enable = true;
          settings.general = {
            before_sleep_cmd = cfg.lockCommand;
            inhibit_sleep = 3;
            ignore_dbus_inhibit = cfg.shell == "dux";
          };
        };
      };
    };
  };
}
