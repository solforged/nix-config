# hyperion — primary Apple Silicon workstation (controller).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/workstation.nix
  ];

  my.onePassword.allowFleetSsh = true;
}
