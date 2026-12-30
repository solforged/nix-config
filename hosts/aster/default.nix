# aster — secondary Apple Silicon workstation (leaf: no outbound fleet SSH).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/workstation.nix
    ../../profiles/personal.nix
    ../../profiles/agents.nix
  ];

  my = {
    ai.local.parakeet.enable = true;
    autoUpdate.enable = true;
    darwin.power.alwaysOn = "ac";
    lanRestoreSsh.enable = true;
    media.enable = true;
    onePassword.allowFleetSsh = false;
    ssh.fleetAliases = false;
  };
}
