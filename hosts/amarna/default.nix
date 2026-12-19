# amarna — bare-metal x86_64 NixOS workstation (controller; Ryzen 9 9950X, RTX PRO 6000 Blackwell).
{ lib, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ../../profiles/base.nix
    ../../profiles/workstation.nix
    ../../profiles/personal.nix
  ];

  # Placeholder root mount until disko.nix lands in M5.
  fileSystems."/" = lib.mkDefault {
    device = "/dev/disk/by-label/nixos";
    fsType = "btrfs";
  };

  my = {
    onePassword.allowFleetSsh = true;
    ssh.fleetAliases = true;
  };
}
