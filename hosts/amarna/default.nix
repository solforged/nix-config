# amarna — bare-metal x86_64 NixOS workstation (Ryzen 9 9950X, RTX PRO 6000 Blackwell).
{ lib, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ../../profiles/base.nix
  ];

  # Placeholder root mount for M1 evaluation; replaced by disko.nix in M5.
  fileSystems."/" = lib.mkDefault {
    device = "/dev/disk/by-label/nixos";
    fsType = "btrfs";
  };
}
