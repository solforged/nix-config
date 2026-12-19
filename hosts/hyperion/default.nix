# hyperion — primary Apple Silicon workstation (controller).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/workstation.nix
    ../../profiles/personal.nix
  ];

  my = {
    onePassword.allowFleetSsh = true;
    ssh.fleetAliases = true;
  };
}
