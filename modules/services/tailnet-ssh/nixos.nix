{
  config,
  host,
  lib,
  ...
}:
let
  cfg = config.my.tailnetSsh;
in
{
  config = lib.mkIf cfg.enable {
    environment.etc."nix-config/tailnet-ssh-authorized-keys" = {
      mode = "0644";
      text = lib.concatMapStrings (key: key + "\n") cfg.authorizedKeys;
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = lib.mkIf (
      config.my.tailscale.mode == "daemon"
    ) [ 22 ];

    services.openssh = {
      enable = true;
      # Keep port 22 scoped to tailscale0 when Tailscale daemon is enabled.
      openFirewall = lib.mkDefault (config.my.tailscale.mode != "daemon");
      authorizedKeysInHomedir = false;
      authorizedKeysFiles = lib.mkForce [ "/etc/nix-config/tailnet-ssh-authorized-keys" ];
      settings = {
        AllowUsers = [ host.user ];
        AuthenticationMethods = "publickey";
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "no";
        AllowTcpForwarding = "no";
        AllowAgentForwarding = "no";
        X11Forwarding = false;
        GatewayPorts = "no";
        PermitTunnel = "no";
      };
    };
  };
}
