# Personal fleet slice (separated from workstation so work machines stay clean).
{ lib, ... }:
{
  my = {
    git.requireSignedPush = lib.mkDefault true;
    workstationApps.personal = lib.mkDefault true;
  };
}
