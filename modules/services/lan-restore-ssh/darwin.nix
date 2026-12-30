{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.lanRestoreSsh;

  authorizedKeysFile = "${host.home}/.ssh/nineveh-restore-authorized-keys";
  hostKey = "${host.home}/.ssh/nineveh-restore-host_ed25519";
  logFile = "${host.home}/Library/Logs/nix-config-lan-restore-sshd.log";

  sshdConfig = pkgs.writeText "sshd_config.lan-restore" ''
    Port ${toString cfg.port}
    HostKey ${hostKey}
    PidFile none
    AuthenticationMethods publickey
    PubkeyAuthentication yes
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    PermitEmptyPasswords no
    PermitRootLogin no
    AllowUsers ${host.user}
    AllowTcpForwarding no
    AllowAgentForwarding no
    AllowStreamLocalForwarding no
    X11Forwarding no
    GatewayPorts no
    PermitTunnel no
    DisableForwarding yes
    PermitUserEnvironment no
    AuthorizedKeysFile ${authorizedKeysFile}
    StrictModes yes
    UsePAM no
    LogLevel INFO
  '';

  runner = pkgs.writeShellApplication {
    name = "nix-config-lan-restore-sshd";
    runtimeInputs = [ pkgs.coreutils ];
    runtimeEnv = {
      LAN_RESTORE_PORT = toString cfg.port;
      LAN_RESTORE_CONFIG = "${sshdConfig}";
      LAN_RESTORE_HOST_KEY = hostKey;
      LAN_RESTORE_AUTHORIZED_KEYS = authorizedKeysFile;
    };
    text = builtins.readFile ./run.sh;
  };
in
{
  config = lib.mkIf cfg.enable {
    launchd.user.agents.nix-config-lan-restore-sshd.serviceConfig = {
      ProgramArguments = [ (lib.getExe runner) ];
      KeepAlive = true;
      RunAtLoad = true;
      StandardOutPath = logFile;
      StandardErrorPath = logFile;
    };
  };
}
