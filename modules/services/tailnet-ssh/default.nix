{
  config,
  host,
  lib,
  ...
}:
let
  cfg = config.my.tailnetSsh;
  identity = config.my.identity;
in
{
  imports = lib.optional host.isDarwin ./darwin.nix ++ lib.optional host.isNixos ./nixos.nix;

  options.my.tailnetSsh = {
    enable = lib.mkEnableOption ''
      tailnet-only OpenSSH server restricted to root-owned authorized keys
      (/etc/nix-config/tailnet-ssh-authorized-keys) with forwarding disabled
    '';

    autoPublish = lib.mkEnableOption ''
      automatic `tailscale serve --bg --tcp=22` publishing for the macOS
      127.0.0.1:22022 OpenSSH LaunchDaemon (intended for headless Macs)
    '';

    authorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = identity.fleetControllerKeys ++ identity.fleetSshKeys ++ identity.yubikeySshKeys;
      defaultText = lib.literalExpression "config.my.identity.fleetControllerKeys ++ config.my.identity.fleetSshKeys ++ config.my.identity.yubikeySshKeys";
      description = ''
        Public keys allowed to log in over OpenSSH TCP 22 as the primary user.
        ~/.ssh/authorized_keys is reserved for Tern remote and ignored by sshd.
        An empty list fails closed (rejects all OpenSSH logins) until keys are
        enrolled.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        # Without Tailscale there is no tailnet listener to scope sshd to; on
        # NixOS port 22 would otherwise open on every interface.
        assertion = config.my.tailscale.mode != "off";
        message = "my.tailnetSsh requires Tailscale (set my.tailscale.mode).";
      }
    ];
  };
}
