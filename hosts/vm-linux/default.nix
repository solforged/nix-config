# vm-linux — aarch64-linux NixOS test VM for local linux-builder and CI verification.
{
  host,
  lib,
  ...
}:
{
  imports = [
    ../../profiles/base.nix
  ];

  # Keep VM/CI closures lean while still exercising tailscale and tailnet-ssh.
  my = {
    bulla.enable = false;
    fonts.enable = false;
    tailscale.mode = "daemon";
  };

  # Root mount for toplevel evaluation; virtualisation.vmVariant manages VM disks.
  fileSystems."/" = lib.mkDefault {
    device = "/dev/vda";
    fsType = "ext4";
  };

  networking = {
    networkmanager.enable = false;
    useDHCP = lib.mkDefault true;
  };

  services.fwupd.enable = false;

  virtualisation.vmVariant = {
    virtualisation = {
      cores = 2;
      graphics = false;
      memorySize = 2048;
    };

    users.users.${host.user}.initialPassword = "vm";
  };
}
