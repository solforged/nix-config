# amarna — bare-metal x86_64 NixOS workstation (controller; Ryzen 9 9950X, RTX PRO 6000 Blackwell).
{
  lib,
  pkgs,
  ...
}:
let
  razerUdevRule = pkgs.replaceVars ./99-razer-leviathan-v2-x.rules {
    amixer = lib.getExe' pkgs.alsa-utils "amixer";
  };
  razerUdevRules = pkgs.runCommand "razer-leviathan-v2-x-udev-rules" { } ''
    install -Dm644 ${razerUdevRule} "$out/lib/udev/rules.d/99-razer-leviathan-v2-x.rules"
  '';
in
{
  imports = [
    ./disko.nix
    ./hardware-configuration.nix
    ../../profiles/base.nix
    ../../profiles/workstation.nix
    ../../profiles/personal.nix
    ../../profiles/agents.nix
  ];

  # Build CUDA extensions only for the RTX PRO 6000 Blackwell (compute 12.0).
  nixpkgs.config.cudaCapabilities = [ "12.0" ];

  # Linux 7.2+ carries mainline MediaTek MT7927 Wi-Fi 7 (ProArt X870E) and
  # Zen 5 (Ryzen 9 9950X) improvements; works with NVIDIA open driver for
  # RTX PRO 6000 Blackwell.
  boot = {
    kernelPackages = pkgs.linuxPackages_latest;

    # The boot menu and disk unlock prompt draw through the GPU's UEFI GOP
    # until nvidia-drm takes over at 4K; Lanzaboote inherits consoleMode here.
    loader.systemd-boot.consoleMode = "max";
  };

  hardware = {
    cpu.amd.updateMicrocode = lib.mkDefault true;
    enableRedistributableFirmware = lib.mkDefault true;
  };

  # Phone pairing scoped to Tailscale (add amarna by Tailscale IP after opening
  # TCP/UDP 1714-1764 in the tailnet ACL); UWSM launches kdeconnectd with Hyprland.
  programs.kdeconnect = {
    enable = true;
    openFirewall = false;
  };

  networking.firewall.interfaces.tailscale0 =
    let
      kdeconnectPorts = [
        {
          from = 1714;
          to = 1764;
        }
      ];
    in
    {
      allowedTCPPortRanges = kdeconnectPorts;
      allowedUDPPortRanges = kdeconnectPorts;
    };

  services = {
    btrfs.autoScrub = {
      enable = true;
      interval = "monthly";
      fileSystems = [ "/" ];
    };

    # DigitalPersona U.are.U 4500 via libfprint for sudo and 1Password (polkit) unlock;
    # PAM fprintAuth stays opt-in per service (see modules/security/sudo/nixos.nix).
    fprintd.enable = true;

    # WebHID access for Keychron Q6 Max (3434:*) and ALSA hardware PCM pin for
    # Razer Leviathan V2 X (1532:054a) paired with PipeWire soft-mixer below.
    udev.packages = [
      pkgs.keychron-udev-rules
      razerUdevRules
    ];
  };

  my = {
    ai = {
      hermes = {
        enable = false;
        desktop.enable = false;
        nota.enable = false;
      };
      local = {
        parakeet.enable = true;
        glimmer.enable = true;
      };
      memory = {
        render.enable = true;
        compile.enable = true;
        titulus.enable = true;
      };
      insights.lessons.enable = true;
      sandbox.ompByDefault = true;
    };
    bookarr = {
      enable = true;
      libraryDir = "/mnt/nineveh/media/Books";
    };
    theme.name = "solforge";
    autoUpdate.enable = true;
    gaming.enable = true;
    media.enable = true;
    onePassword.allowFleetSsh = true;
    ssh.fleetAliases = true;

    nixos = {
      nas = {
        enable = true;
        host = "nineveh";
        shares = {
          data.mountPoint = "/mnt/nineveh/data";
          media.mountPoint = "/mnt/nineveh/media";
        };
        username = "sol";
        credentialsFile = "/etc/nix-config/nineveh-smb.cred";
      };
      nvidia.enable = true;
      secureBoot.enable = true;
      workstation = {
        enable = true;
        shell = "solforge";
        # 32" 4K panel: 1.25 gives a 3072x1728 logical desktop.
        monitorScale = 1.25;
      };
    };
  };

  hm = {
    home.packages = [
      pkgs.python3Packages.huggingface-hub
    ];

    xdg.configFile."wireplumber/wireplumber.conf.d/51-razer-leviathan-v2-x-soft-mixer.conf".source =
      ./razer-leviathan-v2-x-soft-mixer.conf;
  };
}
