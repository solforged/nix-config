{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
{
  boot.loader = {
    systemd-boot = {
      enable = lib.mkDefault true;
      configurationLimit = lib.mkDefault 10;
      # The editor allows init=/bin/sh at the console, a root shell with no password.
      editor = lib.mkDefault false;
    };
    efi.canTouchEfiVariables = lib.mkDefault true;
  };

  zramSwap.enable = lib.mkDefault true;

  # Opt in per host (microvm.nix defaults host.enable to true when imported).
  microvm.host.enable = lib.mkDefault false;

  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      auto-optimise-store = true;
      use-xdg-base-directories = true;
      # Not @wheel: a trusted user is root-equivalent through the daemon,
      # which would let anything running as the user skip sudo authentication.
      trusted-users = [ "root" ];
      # Service users never need the daemon; keeps its socket out of reach
      # of a compromised service.
      allowed-users = [ "@wheel" ];
    };
    gc = {
      automatic = lib.mkDefault (!config.my.nh.enable);
      dates = lib.mkDefault "weekly";
      options = lib.mkDefault "--delete-older-than 14d";
    };
  };

  networking = {
    hostName = host.name;
    networkmanager.enable = lib.mkDefault true;
    nftables.enable = lib.mkDefault true;
    firewall.enable = lib.mkDefault true;
  };

  time.timeZone = lib.mkDefault "America/Los_Angeles";
  i18n.defaultLocale = lib.mkDefault "en_US.UTF-8";

  services = {
    # Firmware updates (UEFI, NVMe, peripherals) via LVFS.
    fwupd.enable = lib.mkDefault true;

    # Creates users and groups from a systemd unit instead of the Perl
    # activation script; keeps existing entries while users stay mutable.
    userborn.enable = lib.mkDefault true;
  };

  users.users.${host.user} = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "networkmanager"
    ];
    autoSubUidGidRange = true;
  };

  environment.systemPackages = [
    pkgs.curl
    pkgs.git
    pkgs.vim
  ];

  system = {
    inherit (host) stateVersion;
    configurationRevision = inputs.self.rev or inputs.self.dirtyRev or null;
  };
}
