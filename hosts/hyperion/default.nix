# hyperion — primary Apple Silicon workstation (controller).
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/workstation.nix
    ../../profiles/personal.nix
    ../../profiles/agents.nix
  ];

  my = {
    ai = {
      hermes = {
        enable = false;
        desktop.enable = false;
      };
      local = {
        parakeet.enable = true;
      };
      pi = {
        enable = false;
        roam.enable = false;
      };
      # Room for several sessions building at once; idle memory stays with the host.
      sandbox = {
        mem = 16384;
        vcpu = 8;
      };
    };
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
