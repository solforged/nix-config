{
  host,
  lib,
  ...
}:
{
  imports = lib.optional host.isDarwin ./darwin.nix ++ lib.optional host.isNixos ./nixos.nix;

  options.my.sudo = {
    enable = lib.mkEnableOption "platform sudo hardening (Touch ID on macOS, sudo-rs and optional pam_u2f on NixOS)";
  };
}
