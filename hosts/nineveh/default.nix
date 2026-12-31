# nineveh — always-on Minisforum N5 Pro NAS (Ryzen AI 9 HX PRO 370, 64GB ECC DDR5).
# Root is LUKS2 + Btrfs on the stock 128GB OS SSD; the five SATA bays hold the
# ZFS data pool `tank`. Setup notes live in docs/nineveh.md.
{
  lib,
  pkgs,
  ...
}:
{
  imports = [
    ./disko.nix
    ./hardware-configuration.nix
    ./storage.nix
    ./services.nix
    ./downloads.nix
    ./cache.nix
    ./alerts.nix
    ../../profiles/base.nix
    ../../profiles/headless.nix
  ];

  # Stay on the default NixOS kernel (6.18 LTS in this nixpkgs): it carries the
  # Radeon 890M, RTL8126 5GbE, AQC113 10GbE, and Family 1Ah EDAC, and OpenZFS
  # supports it from the binary cache. linuxPackages_latest would break the
  # ZFS kernel module.
  hardware = {
    cpu.amd.updateMicrocode = lib.mkDefault true;
    enableRedistributableFirmware = lib.mkDefault true;
    # amd64_edac reports corrected ECC errors from the two DDR5 SO-DIMMs.
    rasdaemon.enable = true;
  };

  networking.hostId = "698630f1";

  # A NAS does not sleep, and the 10GbE NIC revision on some units froze its
  # link after resume from suspend.
  systemd.targets = {
    sleep.enable = false;
    suspend.enable = false;
  };

  environment.systemPackages = with pkgs; [
    edac-utils
    lm_sensors
    nvme-cli
    pciutils
    smartmontools
  ];

  my = {
    # Always-on Hermes Agent gateway isolated inside a NixOS MicroVM behind
    # Tailscale Services (https://hermes.ostrich-rigel.ts.net).
    ai.hermes.gateway = {
      enable = false;
      publicUrl = "https://hermes.ostrich-rigel.ts.net";
      nota.enable = false;
    };
    # Headless management over Tailscale: Tern remote (UDP 8376), the
    # verified signed-pull daemon, and the Bulla trust hub (signing + ntfy).
    autoUpdate.enable = true;
    bullaHub.enable = true;
    tern.enable = true;
    nixos.secureBoot = {
      enable = true;
      # No monitor or keyboard: unlock the LUKS volume with the TPM2 slot
      # alone, sealed to Secure Boot state (PCR 7) and PCR 15 = 0.
      tpm2Pin = false;
    };
  };
}
