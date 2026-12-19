# amarna — bare-metal x86_64 NixOS workstation (controller; Ryzen 9 9950X, RTX PRO 6000 Blackwell).
{ lib, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ../../profiles/base.nix
    ../../profiles/workstation.nix
    ../../profiles/personal.nix
    ../../profiles/agents.nix
  ];

  # Placeholder root mount until disko.nix lands in M5.
  fileSystems."/" = lib.mkDefault {
    device = "/dev/disk/by-label/nixos";
    fsType = "btrfs";
  };

  my = {
    gaming.enable = true;
    # 32" 4K monitor at 1.25x Hyprland scale renders 12pt larger than macOS HiDPI.
    ghostty.fontSize = 10;
    media.enable = true;
    onePassword.allowFleetSsh = true;
    ssh.fleetAliases = true;
  };
}
