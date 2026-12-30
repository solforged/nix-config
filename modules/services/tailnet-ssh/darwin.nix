{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.tailnetSsh;
  port = 22022;

  authorizedKeysFile = pkgs.writeText "tailnet-ssh-authorized-keys" (
    lib.concatMapStrings (key: key + "\n") cfg.authorizedKeys
  );

  # Separate from macOS Remote Login (leave that off): Remote Login's launchd
  # socket listens on every interface regardless of ListenAddress.
  sshdConfig = pkgs.writeText "sshd_config.tailnet" ''
    Port ${toString port}
    ListenAddress 127.0.0.1
    PidFile none
    AuthenticationMethods publickey
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    PermitRootLogin no
    AllowUsers ${host.user}
    AllowTcpForwarding no
    AllowAgentForwarding no
    X11Forwarding no
    GatewayPorts no
    PermitTunnel no
    DisableForwarding yes
    AuthorizedKeysFile none
    AuthorizedKeysCommand /bin/cat /etc/nix-config/tailnet-ssh-authorized-keys
    AuthorizedKeysCommandUser _sshd
  '';

  publishScript = pkgs.writeShellApplication {
    name = "nix-config-tailnet-ssh-publish";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    runtimeEnv = {
      LISTEN_PORT = toString port;
    };
    text = builtins.readFile ./publish.sh;
  };
in
{
  config = lib.mkIf cfg.enable {
    environment.etc."nix-config/tailnet-ssh-authorized-keys".source = authorizedKeysFile;

    launchd.daemons = {
      nix-config-tailnet-sshd.serviceConfig = {
        ProgramArguments = [
          "/usr/sbin/sshd"
          "-D"
          "-f"
          "${sshdConfig}"
        ];
        KeepAlive = true;
        RunAtLoad = true;
      };

      nix-config-tailnet-ssh-publish = lib.mkIf cfg.autoPublish {
        serviceConfig = {
          ProgramArguments = [ (lib.getExe publishScript) ];
          RunAtLoad = true;
          StartInterval = 300;
          StandardOutPath = "/var/log/nix-config-tailnet-ssh-publish.log";
          StandardErrorPath = "/var/log/nix-config-tailnet-ssh-publish.log";
        };
      };
    };
  };
}
