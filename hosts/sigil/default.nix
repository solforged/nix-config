# sigil — always-on headless Mac Studio (leaf: auto-published SSH).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/headless.nix
    ../../profiles/personal.nix
  ];

  my = {
    ssh.fleetAliases = false;
    tailnetSsh.autoPublish = true;
  };
}
