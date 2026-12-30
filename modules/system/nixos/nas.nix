{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.nixos.nas;
in
{
  options.my.nixos.nas = {
    enable = lib.mkEnableOption "tailnet CIFS NAS automount";

    host = lib.mkOption {
      type = lib.types.str;
      example = "nineveh";
      description = "Tailnet hostname or FQDN of the SMB/CIFS NAS server.";
    };

    share = lib.mkOption {
      type = lib.types.str;
      example = "data";
      description = "SMB share name exported by the NAS.";
    };

    mountPoint = lib.mkOption {
      type = lib.types.str;
      example = "/mnt/nineveh/data";
      description = "Local directory path where the share is automounted on first access.";
    };

    username = lib.mkOption {
      type = lib.types.str;
      example = "sol";
      description = "SMB username used to authenticate to the NAS.";
    };

    credentialsFile = lib.mkOption {
      type = lib.types.str;
      example = "/etc/nix-config/nineveh-smb.cred";
      description = "Root-owned file (0600) containing SMB credentials (for example, `password=...`).";
    };

    domain = lib.mkOption {
      type = lib.types.str;
      default = "WORKGROUP";
      description = "SMB workgroup or domain.";
    };

    idleTimeout = lib.mkOption {
      type = lib.types.str;
      default = "10min";
      description = "Systemd automount idle timeout before unmounting (`0` disables idle unmount).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ pkgs.cifs-utils ];

    # Automount on first access so boot never blocks waiting on Tailscale.
    fileSystems.${cfg.mountPoint} = {
      device = "//${cfg.host}/${cfg.share}";
      fsType = "cifs";
      options = [
        "x-systemd.automount"
        "noauto"
        "x-systemd.idle-timeout=${cfg.idleTimeout}"
        "x-systemd.device-timeout=5s"
        "x-systemd.mount-timeout=30s"
        "x-systemd.after=network-online.target"
        "x-systemd.after=tailscaled.service"
        "_netdev"
        "username=${cfg.username}"
        "domain=${cfg.domain}"
        "credentials=${cfg.credentialsFile}"
        "uid=${host.user}"
        "gid=${config.users.users.${host.user}.group}"
        "file_mode=0644"
        "dir_mode=0755"
        "iocharset=utf8"
        "nosuid"
        "nodev"
        "noexec"
      ];
    };
  };
}
