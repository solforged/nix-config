# Shared agent profile imported uniformly across fleet hosts.
{ lib, ... }:
{
  my.ai.enable = lib.mkDefault true;
}
