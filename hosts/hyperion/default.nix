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
        enable = true;
        desktop.enable = true;
        gateway.enable = true;
      };
      local = {
        parakeet.enable = true;
        glimmer.enable = true;
      };
      # Sole nightly wiki dreamer until amarna takes over with local CUDA models.
      memory.dream.runner.enable = true;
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
