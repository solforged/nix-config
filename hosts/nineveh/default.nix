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

  boot = {
    supportedFilesystems = [ "zfs" ];
    # Do not declare `zfs.extraPools = [ "tank" ]` until the pool exists: a
    # missing pool makes zfs-import-tank.service wait 60 seconds and exit 1,
    # so every `nixos-rebuild switch` (including auto-update) exits 4.
  };

  networking.hostId = "698630f1";

  # SMB is exposed only on the tailnet, like SSH and Tern remote.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 445 ];

  # Samba's Unix account is `admin`; map the legacy Codex SMB username `sol`
  # to it so existing clients and the new amarna credential file keep working.
  environment.etc."samba/smbusers" = {
    mode = "0644";
    text = "admin = sol\n";
  };

  services = {
    smartd.enable = true;

    samba = {
      enable = true;
      nmbd.enable = false;
      winbindd.enable = false;
      settings = {
        global = {
          workgroup = "WORKGROUP";
          "server string" = "nineveh NAS";
          "server min protocol" = "SMB2";
          "server max protocol" = "SMB3";
          "smb ports" = "445";
          "map to guest" = "Never";
          "username map" = "/etc/samba/smbusers";
          "ea support" = "yes";
          "load printers" = "no";
          "printing" = "bsd";
          "printcap name" = "/dev/null";
          "disable spoolss" = "yes";
          "usershare max shares" = "0";
        };
        data = {
          path = "/tank/data";
          comment = "nineveh data";
          "browsable" = "yes";
          "read only" = "no";
          "valid users" = [
            "admin"
            "sol"
          ];
          "force user" = "admin";
          "force group" = "users";
          "create mask" = "0664";
          "directory mask" = "0775";
          "vfs objects" = [
            "catia"
            "fruit"
            "streams_xattr"
          ];
          "fruit:metadata" = "stream";
          "fruit:resource" = "stream";
          "fruit:encoding" = "native";
        };
      };
    };

    zfs = {
      autoScrub.enable = true;
      # The data pool is spinning disks, where periodic TRIM does nothing.
      trim.enable = false;
    };
  };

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
    # Headless management over Tailscale: Tern remote (UDP 8376), the
    # verified signed-pull daemon, and the Bulla trust hub (signing + ntfy +
    # Bramble signaling relay + encrypted WebDAV backups).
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
