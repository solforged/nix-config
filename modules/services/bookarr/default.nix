# bookarr: personal book request queue. Searches Project Gutenberg first, then
# Many Archives (libgen catalogue), and imports verified EPUB/PDF files into the
# NAS book library over the Samba media mount.
{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.bookarr;
  group = config.users.users.${cfg.user}.group;
in
{
  options.my.bookarr = {
    enable = lib.mkEnableOption "bookarr book acquisition queue";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.nix-config-bookarr;
      description = "bookarr package to run.";
    };

    user = lib.mkOption {
      type = lib.types.str;
      default = host.user;
      description = ''
        User that runs bookarr. It must be able to write to the mounted library
        share (the CIFS mount maps everything to the NAS share user).
      '';
    };

    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0";
      description = "Address the HTTP server binds to.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8790;
      description = "TCP port for the web UI on the tailnet interface.";
    };

    libraryDir = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/nineveh/media/Books";
      description = "Book library directory where requested books are imported.";
    };

    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/bookarr";
      description = "Directory holding the SQLite request queue.";
    };

    openTailscalePort = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Open the web UI port on the tailscale0 interface only.";
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !cfg.enable || host.isNixos;
          message = "my.bookarr is supported only on NixOS hosts.";
        }
      ];
    }
    (lib.optionalAttrs host.isNixos {
      systemd.tmpfiles.rules = lib.optional cfg.enable "d ${cfg.stateDir} 0750 ${cfg.user} ${group} -";

      systemd.services.bookarr = lib.mkIf cfg.enable {
        description = "bookarr book request queue";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        environment = {
          BOOKARR_DB = "${cfg.stateDir}/bookarr.sqlite3";
          BOOKARR_LIBRARY = cfg.libraryDir;
          BOOKARR_HOST = cfg.listenAddress;
          BOOKARR_PORT = toString cfg.port;
          SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
        };
        serviceConfig = {
          ExecStart = lib.getExe cfg.package;
          User = cfg.user;
          Group = group;
          WorkingDirectory = cfg.stateDir;
          Restart = "on-failure";
          RestartSec = 5;
          NoNewPrivileges = true;
          PrivateTmp = true;
        };
      };

      networking.firewall.interfaces.tailscale0.allowedTCPPorts = lib.optional (
        cfg.enable && cfg.openTailscalePort
      ) cfg.port;
    })
  ];
}
