# hyperion — primary Apple Silicon workstation (controller).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/workstation.nix
    ../../profiles/personal.nix
    ../../profiles/agents.nix
  ];

  my = {
    darwin.homebrew.casks = [
      "calibre"
      "iina"
      "tinycast"
    ];
    gaming.enable = true;
    media.enable = true;
    onePassword.allowFleetSsh = true;
    ssh.fleetAliases = true;
  };
}
