# Nineveh trust-hub services:
#   1. Bulla signing hub (HTTPS via Tailscale Let's Encrypt, TCP 8443 on tailscale0)
#   2. Tailnet-only ntfy-sh push server for neos approval notifications (TCP 2586)
{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.bullaHub;
  bullaPkg = inputs.bulla.packages.${host.system}.bulla;

  jsonFormat = pkgs.formats.json { };
  hubConfigFile = jsonFormat.generate "bulla-hub.json" {
    listen_addr = ":${toString cfg.port}";
    public_origin = "https://${cfg.fqdn}:${toString cfg.port}";
    rp_id = cfg.fqdn;
    user_name = config.my.identity.user;
    use_tailscale_tls = true;
    admin_socket = "/run/bulla/admin.sock";
    state_dir = "/var/lib/bulla/state";
    git_sign_key_path = cfg.gitSignKeyPath;
    auth_key_path = cfg.authKeyPath;
    age_identity_path = cfg.ageIdentityPath;
    age_bin = lib.getExe pkgs.age;
    require_mlock = true;
    ntfy_url = lib.optionalString cfg.ntfy.enable "http://127.0.0.1:${toString cfg.ntfy.port}/${cfg.ntfy.topic}";
    inherit (cfg) hosts;
    lease_seconds = cfg.leaseSeconds;
    request_ttl_seconds = cfg.requestTtlSeconds;
    sandbox_rate_limit = cfg.sandboxRateLimit;
    host_rate_limit = cfg.hostRateLimit;
  };
in
{
  options.my.bullaHub = {
    enable = lib.mkEnableOption "Bulla tailnet signing hub and ntfy-sh push server";

    fqdn = lib.mkOption {
      type = lib.types.str;
      default = "${host.name}.ostrich-rigel.ts.net";
      description = "Tailscale MagicDNS FQDN used for Let's Encrypt TLS and WebAuthn RP ID.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8443;
      description = "TCP port on tailscale0 serving the Bulla HTTPS hub.";
    };

    gitSignKeyPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/bulla/keys/git-sign.key.age";
      description = "Path to the TPM2/age-sealed canonical Git signing Ed25519 private key.";
    };

    authKeyPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/bulla/keys/auth.key.age";
      description = "Path to the TPM2/age-sealed canonical SSH/PAM auth Ed25519 private key.";
    };

    ageIdentityPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/bulla/keys/tpm-identity.txt";
      description = "Path to the age-plugin-tpm identity file bound to this host's TPM2.";
    };

    hosts = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.enum [
          "controller"
          "leaf"
          "approver"
        ]
      );
      default = {
        hyperion = "controller";
        amarna = "controller";
        aster = "leaf";
        sigil = "leaf";
        nineveh = "leaf";
        neos = "approver";
      };
      description = "Authorized Tailscale shortnames and roles accepted by the signing hub.";
    };

    leaseSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 300;
      description = "Duration in seconds for optional per-(host, action) batch approval leases.";
    };

    requestTtlSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 120;
      description = "Seconds an unapproved signing request waits before expiring.";
    };

    sandboxRateLimit = lib.mkOption {
      type = lib.types.ints.positive;
      default = 5;
      description = "Maximum Temenos sandbox approval requests per minute per host.";
    };

    hostRateLimit = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Maximum host approval requests per minute.";
    };

    ntfy = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Run a tailnet-only ntfy-sh server for zero-FCM push notifications to neos.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 2586;
        description = "TCP port on tailscale0 for ntfy-sh.";
      };

      topic = lib.mkOption {
        type = lib.types.str;
        default = "bulla-approvals";
        description = "ntfy topic subscribed to by neos for Bulla approval pushes.";
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = host.isNixos;
            message = "my.bullaHub is supported only on NixOS hosts.";
          }
          {
            assertion = config.my.tailscale.mode == "daemon";
            message = "my.bullaHub requires my.tailscale.mode = \"daemon\".";
          }
        ];
      }
      (lib.optionalAttrs host.isNixos {
        environment.systemPackages = [
          bullaPkg
          pkgs.age
          pkgs.age-plugin-tpm
          pkgs.age-plugin-yubikey
        ];

        users.groups.bulla = { };
        users.users.bulla = {
          isSystemUser = true;
          group = "bulla";
          extraGroups = lib.optional config.security.tpm2.enable config.security.tpm2.tssGroup;
          home = "/var/lib/bulla";
        };

        networking.firewall.interfaces.${config.services.tailscale.interfaceName}.allowedTCPPorts = [
          cfg.port
        ]
        ++ lib.optional cfg.ntfy.enable cfg.ntfy.port;

        systemd = {
          tmpfiles.rules = [
            "d /var/lib/bulla 0700 bulla bulla -"
            "d /var/lib/bulla/keys 0700 bulla bulla -"
            "d /var/lib/bulla/state 0700 bulla bulla -"
          ];

          services = {
            bulla-hub = {
              description = "Bulla tailnet SSH/Git signing hub";
              after = [
                "network-online.target"
                "tailscaled.service"
              ]
              ++ lib.optional cfg.ntfy.enable "ntfy-sh.service";
              wants = [ "network-online.target" ];
              wantedBy = [ "multi-user.target" ];
              path = [
                pkgs.age
                pkgs.age-plugin-tpm
                pkgs.age-plugin-yubikey
              ];
              unitConfig = {
                # Stay dormant until `bulla init` seals the canonical keys into place.
                ConditionPathExists = [
                  cfg.gitSignKeyPath
                  cfg.authKeyPath
                ];
              };
              serviceConfig = {
                User = "bulla";
                Group = "bulla";
                ExecStart = "${lib.getExe bullaPkg} hub --config ${hubConfigFile}";
                Restart = "on-failure";
                RestartSec = 3;
                RuntimeDirectory = "bulla";
                RuntimeDirectoryMode = "0750";
                LimitMEMLOCK = "infinity";
                NoNewPrivileges = true;
                PrivateTmp = true;
                ProtectSystem = "strict";
                ProtectHome = true;
                ReadWritePaths = [
                  "/var/lib/bulla"
                  "/run/bulla"
                ];
                DeviceAllow = [
                  "/dev/tpmrm0 rw"
                  "/dev/tpm0 rw"
                ];
              };
            };
          };
        };

        services = {
          tailscale.permitCertUid = "bulla";

          ntfy-sh = lib.mkIf cfg.ntfy.enable {
            enable = true;
            settings = {
              base-url = "http://${cfg.fqdn}:${toString cfg.ntfy.port}";
              listen-http = ":${toString cfg.ntfy.port}";
              enable-signup = false;
              enable-login = true;
              behind-proxy = false;
            };
          };
        };
      })
    ]
  );
}
