# aster — secondary Apple Silicon workstation (leaf: no outbound fleet SSH).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/workstation.nix
    ../../profiles/personal.nix
    ../../profiles/agents.nix
  ];

  my = {
    media.enable = true;
    onePassword.allowFleetSsh = false;
    ssh.fleetAliases = false;
  };
}
