# Always-on headless server and remote compute profile.
{
  host,
  lib,
  ...
}:
{
  my = {
    onePassword = {
      enable = lib.mkDefault true;
      desktop = lib.mkDefault false;
      sshAgent = lib.mkDefault false;
    };
    tailscale.mode = lib.mkDefault "daemon";
  }
  // lib.optionalAttrs host.isDarwin {
    darwin = {
      power.alwaysOn = lib.mkDefault "all";
      homebrew.enable = lib.mkDefault true;
    };
  };
}
