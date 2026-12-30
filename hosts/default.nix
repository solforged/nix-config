# Fleet inventory: single source of truth for host metadata.
# Validated by lib/mkHost.nix.
{
  amarna = {
    platform = "nixos";
    system = "x86_64-linux";
    user = "admin";
    stateVersion = "26.11";
    homeStateVersion = "26.11";
  };

  aster = {
    platform = "darwin";
    system = "aarch64-darwin";
    user = "admin";
    stateVersion = 6;
    homeStateVersion = "26.11";
  };

  hyperion = {
    platform = "darwin";
    system = "aarch64-darwin";
    user = "admin";
    stateVersion = 6;
    homeStateVersion = "26.11";
  };

  nineveh = {
    platform = "nixos";
    system = "x86_64-linux";
    user = "admin";
    stateVersion = "26.11";
    homeStateVersion = "26.11";
  };

  sigil = {
    platform = "darwin";
    system = "aarch64-darwin";
    user = "admin";
    stateVersion = 6;
    homeStateVersion = "26.11";
  };

  vm-linux = {
    platform = "nixos";
    system = "aarch64-linux";
    user = "admin";
    stateVersion = "26.11";
    homeStateVersion = "26.11";
  };
}
