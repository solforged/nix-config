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

    networking.firewall.interfaces.${config.services.tailscale.interfaceName}.allowedTCPPorts = [
      22
    ];

    services.openssh = {
      enable = true;
      # Port 22 opens on the tailnet interface only (above).
      openFirewall = false;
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
