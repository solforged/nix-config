# Universal baseline profile imported by every host.
{ lib, ... }:
{
  my = {
    fonts.enable = lib.mkDefault true;
    nh.enable = lib.mkDefault true;
  };
}
