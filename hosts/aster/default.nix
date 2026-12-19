# aster — secondary Apple Silicon workstation (leaf: no outbound fleet SSH).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/workstation.nix
    ../../profiles/personal.nix
  ];

  my = {
    onePassword.allowFleetSsh = false;
    ssh.fleetAliases = false;
  };
}
