# sigil — always-on headless Mac Studio (leaf: auto-published SSH and signed auto-update).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/headless.nix
    ../../profiles/personal.nix
    ../../profiles/agents.nix
  ];

  my = {
    autoUpdate.enable = true;
    lanRestoreSsh.enable = true;
    ssh.fleetAliases = false;
    tailnetSsh.autoPublish = true;
  };
}
