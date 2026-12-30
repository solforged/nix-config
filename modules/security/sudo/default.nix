{
  host,
  lib,
  ...
}:
{
  imports = lib.optional host.isDarwin ./darwin.nix ++ lib.optional host.isNixos ./nixos.nix;

  options.my.sudo = {
    enable = lib.mkEnableOption "platform sudo hardening (Touch ID / pam_rssh on macOS, sudo-rs / pam_u2f / pam_rssh on NixOS)";

    headless = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Skip local physical prompts (Touch ID on macOS, pam_u2f on NixOS) on always-headless hosts.";
    };

    timestampTimeout = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 10;
      description = "Minutes sudo caches credentials before re-authenticating.";
    };

    enableRssh = lib.mkOption {
      type = lib.types.bool;
      default = host.isNixos;
      description = "Enable pam_rssh against /etc/nix-config/sudo-authorized-keys when my.identity.bullaAuthKey is populated (defaults to NixOS until verified on macOS under SIP).";
    };
  };
}
