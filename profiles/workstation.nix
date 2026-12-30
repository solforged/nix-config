# Interactive desktop/laptop workstation profile.
{
  host,
  lib,
  ...
}:
{
  my = {
    bramble.enable = lib.mkDefault true;
    bulla.hardwareAgent.enable = lib.mkDefault true;
    ghostty.enable = lib.mkDefault true;
    onePassword = {
      enable = lib.mkDefault true;
      desktop = lib.mkDefault true;
      sshAgent = lib.mkDefault true;
    };
    periplus.enable = lib.mkDefault true;
    tailscale.mode = lib.mkDefault (if host.isDarwin then "app" else "daemon");
    tern.enable = lib.mkDefault true;
    workstationApps.enable = lib.mkDefault true;
    yubikey.enable = lib.mkDefault true;
  }
  // lib.optionalAttrs host.isDarwin {
    darwin = {
      desktop.enable = lib.mkDefault true;
      dock.enable = lib.mkDefault true;
      homebrew.enable = lib.mkDefault true;
      wallpaper.enable = lib.mkDefault true;
    };
  };
}
