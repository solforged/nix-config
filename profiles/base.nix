# Universal baseline profile imported by every host.
{ lib, ... }:
{
  my = {
    bramble.cli.enable = lib.mkDefault true;
    bulla = {
      enable = lib.mkDefault true;
      useForGitSigning = lib.mkDefault true;
      useForFleetSsh = lib.mkDefault true;
    };
    cli.enable = lib.mkDefault true;
    fnox.enable = lib.mkDefault true;
    fonts.enable = lib.mkDefault true;
    git.enable = lib.mkDefault true;
    neovim.enable = lib.mkDefault true;
    nh.enable = lib.mkDefault true;
    ssh.enable = lib.mkDefault true;
    sudo.enable = lib.mkDefault true;
    tailnetSsh.enable = lib.mkDefault true;
    zsh.enable = lib.mkDefault true;
  };
}
