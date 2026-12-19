# aster — secondary Apple Silicon workstation (leaf: no outbound fleet SSH).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/workstation.nix
  ];

  my.onePassword.allowFleetSsh = false;
}
