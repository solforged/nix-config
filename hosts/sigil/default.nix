# sigil — always-on headless Mac Studio (leaf: auto-published SSH).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/headless.nix
  ];

  my.tailnetSsh.autoPublish = true;
}
