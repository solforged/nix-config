# Isolated NixOS MicroVM guest running the always-on Hermes Agent gateway.
{
  hermesPkg,
  hostStateVersion,
  mkMutableConfigPy,
  # Official Hermes Mobile connector plugin for push notifications and paired devices.
  mobileAppConnector,
  # The nota package and its Hermes plugin, or null for Hermes's built-in memory.
  nota,
  timeZone,
  vm,
}:
{
  lib,
  pkgs,
  ...
}:
let
  hermesHome = "/var/lib/hermes";
  hermesCache = "/var/cache/hermes";
  guestMac = "02:68:65:72:6d:01";
  # Outside hermesHome: a symlink the agent leaves on a mount point there would
  # stop the VM from booting.
  wikiDir = "/var/lib/hermes-wiki";
  opBin = "${pkgs._1password-cli}/bin/op";
  runtimeDir = "/run/user/${toString vm.uid}";

  hermesEnv = {
    HOME = hermesHome;
    HERMES_HOME = hermesHome;
    XDG_CACHE_HOME = hermesCache;
    XDG_RUNTIME_DIR = runtimeDir;
    DBUS_SESSION_BUS_ADDRESS = "unix:path=${runtimeDir}/bus";
    UV_CACHE_DIR = "${hermesCache}/uv";
    NPM_CONFIG_CACHE = "${hermesCache}/npm";
  }
  // lib.optionalAttrs (nota != null) { MEMORY_DIR = wikiDir; };

  guestTools = [
    hermesPkg
    pkgs._1password-cli
    pkgs.bashInteractive
    pkgs.coreutils
    pkgs.curl
    pkgs.git
    pkgs.jq
    pkgs.nodejs
    pkgs.procps
    pkgs.ripgrep
    pkgs.uv
  ]
  ++ lib.optional (nota != null) nota.package;

  pythonYaml = pkgs.python3.withPackages (ps: [ ps.pyyaml ]);

  configSpec = pkgs.writeText "hermes-guest-config-spec.json" (
    builtins.toJSON {
      defaults = { };
      defaultsFiles = [ ];
      overrides = {
        security.redact_secrets = true;
        vault.onepassword.enabled = false;
        secrets.onepassword = {
          binary_path = opBin;
          cache_ttl_seconds = 0;
        };
      };
      overridesFiles = [ ];
      pruneKeys = [ ];
      seedOnly = false;
    }
  );

  gatewayPreStart = pkgs.writeShellApplication {
    name = "hermes-gateway-prestart";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.iproute2
      pythonYaml
    ];
    text = ''
      # Startup reads the raw profile config for secret sources before the
      # managed /etc/hermes/config.yaml overlay applies.
      python3 ${mkMutableConfigPy} yaml ${hermesHome}/config.yaml 600 ${configSpec}

      mkdir -p ${hermesHome}/plugins
      ln -sfn ${mobileAppConnector} ${hermesHome}/plugins/hermes-mobile-app-connector
      ${
        if nota != null then
          ''
            ln -sfn ${nota.plugin} ${hermesHome}/plugins/nota
            # Nota's rules call the wiki ~/wiki. MEMORY_DIR is what it reads.
            ln -sfnT ${wikiDir} ${hermesHome}/wiki \
              || echo "Leaving the existing ${hermesHome}/wiki in place" >&2
          ''
        else
          "rm -f ${hermesHome}/plugins/nota"
      }

      # Wait for the static TAP address and lingering user bus so the Webapp
      # bind never falls back to loopback and cron's systemd-run --user works.
      for _ in $(seq 1 20); do
        if [ -n "$(ip -4 -o addr show to ${vm.guestAddress}/32)" ] && [ -S ${runtimeDir}/bus ]; then
          exit 0
        fi
        sleep 0.5
      done
      echo "Timed out waiting for ${vm.guestAddress} and ${runtimeDir}/bus" >&2
      exit 1
    '';
  };

  gatewayStart = pkgs.writeShellApplication {
    name = "hermes-gateway-start";
    runtimeInputs = [ hermesPkg ];
    text = ''
      if [ -s ${vm.secretsDir}/session-token ]; then
        export HERMES_DASHBOARD_SESSION_TOKEN="file:${vm.secretsDir}/session-token"
      fi
      exec hermes gateway run --external-supervisor
    '';
  };

  # Invoked by the host `sudo hermes-vm` wrapper over the private TAP link.
  vmExec = pkgs.writeShellApplication {
    name = "hermes-vm-exec";
    runtimeInputs = [
      hermesPkg
      pkgs._1password-cli
      pkgs.bashInteractive
    ]
    ++ lib.optional (nota != null) nota.package;
    text = ''
      ${lib.concatStringsSep "\n" (
        lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}") hermesEnv
      )}
      if [ -r ${vm.secretsDir}/op.env ]; then
        set -a
        # shellcheck disable=SC1091
        . ${vm.secretsDir}/op.env
        set +a
      fi
      if [ "''${1:-}" = "--shell" ]; then
        cd ${hermesHome}
        exec bash -l
      fi
      exec hermes "$@"
    '';
  };
in
{
  system.stateVersion = hostStateVersion;
  time.timeZone = timeZone;

  microvm = {
    hypervisor = "cloud-hypervisor";
    inherit (vm) vcpu mem;
    # Free page reporting returns idle RAM to the host's ZFS ARC.
    balloon = true;
    # Enables systemd-notify readiness signaling over vsock.
    vsock.cid = 10;

    interfaces = [
      {
        type = "tap";
        id = vm.tapInterface;
        mac = guestMac;
      }
    ];

    shares = [
      {
        proto = "virtiofs";
        tag = "ro-store";
        source = "/nix/store";
        mountPoint = "/nix/store";
        readOnly = true;
      }
      {
        proto = "virtiofs";
        tag = "hermes-state";
        source = vm.stateDir;
        mountPoint = hermesHome;
      }
      {
        proto = "virtiofs";
        tag = "hermes-cache";
        source = vm.cacheDir;
        mountPoint = hermesCache;
      }
      {
        proto = "virtiofs";
        tag = "hermes-secrets";
        source = vm.secretsDir;
        mountPoint = vm.secretsDir;
        readOnly = true;
      }
    ]
    ++ lib.optional (nota != null) {
      proto = "virtiofs";
      tag = "hermes-wiki";
      source = vm.wikiDir;
      mountPoint = wikiDir;
    };
  };

  networking = {
    hostName = "hermes-gateway";
    useDHCP = false;
    nameservers = [
      "1.1.1.1"
      "9.9.9.9"
    ];
    nftables.enable = true;
    firewall = {
      enable = true;
      extraInputRules = ''
        ip saddr ${vm.hostAddress} tcp dport { ${toString vm.port}, 22 } accept
      '';
    };
  };

  services.resolved.enable = false;

  systemd.network = {
    enable = true;
    networks."10-hermes" = {
      matchConfig.MACAddress = guestMac;
      address = [ "${vm.guestAddress}/30" ];
      routes = [ { Gateway = vm.hostAddress; } ];
      networkConfig = {
        LinkLocalAddressing = "no";
        IPv6AcceptRA = false;
      };
    };
  };

  users = {
    groups.hermes.gid = vm.uid;
    users.hermes = {
      isSystemUser = true;
      inherit (vm) uid;
      group = "hermes";
      home = hermesHome;
      createHome = false;
      shell = pkgs.bashInteractive;
      linger = true;
      description = "Hermes Agent gateway";
    };
  };

  services.openssh = {
    enable = true;
    openFirewall = false;
    listenAddresses = [
      {
        addr = vm.guestAddress;
        port = 22;
      }
    ];
    hostKeys = [
      {
        path = "${vm.secretsDir}/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];
    settings = {
      AllowUsers = [ "hermes" ];
      PermitRootLogin = "no";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      AllowTcpForwarding = "no";
      AllowAgentForwarding = "no";
      X11Forwarding = false;
      AuthorizedKeysFile = "${vm.secretsDir}/authorized_keys";
    };
  };

  # Unattended/cron approval deny-locks are intentionally omitted here: the
  # MicroVM kernel, virtiofs mounts, and host egress firewall are the boundary.
  environment = {
    etc."hermes/config.yaml".text = builtins.toJSON (
      {
        webapp = {
          enabled = true;
          host = vm.guestAddress;
          inherit (vm) port;
          public_url = vm.publicUrl;
        };
        dashboard.trusted_proxies = [ vm.hostAddress ];
        plugins.enabled = [ "hermes-mobile-app-connector" ];
        platforms = {
          api_server.enabled = false;
          webhook.enabled = false;
          msgraph_webhook.enabled = false;
        };
        security.redact_secrets = true;
        vault.onepassword.enabled = false;
      }
      // lib.optionalAttrs (nota != null) {
        memory = {
          memory_enabled = false;
          user_profile_enabled = false;
          provider = "nota";
        };
      }
    );

    systemPackages = guestTools ++ [ vmExec ];
  };

  systemd = {
    # Ephemeral tmpfs / starts without /var/lib/systemd/linger, so seed the
    # linger marker early before systemd-logind launches user@<uid>.service.
    tmpfiles.rules = [
      "d /var/lib/systemd/linger 0755 root root -"
      "f /var/lib/systemd/linger/hermes 0644 root root -"
    ];

    services = {
      sshd.unitConfig.RequiresMountsFor = [ vm.secretsDir ];

      hermes-gateway = {
        description = "Hermes Agent gateway and Webapp";
        wantedBy = [ "multi-user.target" ];
        wants = [
          "network-online.target"
          "user@${toString vm.uid}.service"
        ];
        after = [
          "network.target"
          "systemd-user-sessions.service"
          "user@${toString vm.uid}.service"
        ];
        unitConfig.RequiresMountsFor = [
          hermesHome
          hermesCache
          vm.secretsDir
        ]
        ++ lib.optional (nota != null) wikiDir;
        path = guestTools ++ [ pkgs.systemd ];
        environment = hermesEnv // {
          HERMES_SUPERVISED_CHILD = "1";
        };
        serviceConfig = {
          User = "hermes";
          Group = "hermes";
          WorkingDirectory = hermesHome;
          EnvironmentFile = [ "${vm.secretsDir}/op.env" ];
          ExecStartPre = lib.getExe gatewayPreStart;
          ExecStart = lib.getExe gatewayStart;
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStopSec = 60;
          UMask = "0077";
        };
      };
    };
  };
}
