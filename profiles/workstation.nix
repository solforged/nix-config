# Interactive desktop/laptop workstation profile.
{
  host,
  lib,
  ...
}:
{
  my = {
    onePassword = {
      enable = lib.mkDefault true;
      desktop = lib.mkDefault true;
      sshAgent = lib.mkDefault true;
    };
    yubikey.enable = lib.mkDefault true;
  }
  // lib.optionalAttrs host.isDarwin {
    darwin.homebrew.enable = lib.mkDefault true;
  };
}
