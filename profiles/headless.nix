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
  }
  // lib.optionalAttrs host.isDarwin {
    darwin.homebrew.enable = lib.mkDefault true;
  };
}
