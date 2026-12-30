# Always-on Hermes Agent gateway isolated inside a NixOS MicroVM (cloud-hypervisor).
# The guest runs in its own kernel and network namespace with no visibility into
# host loopback services, /var/lib/bulla, /dev/tpm*, or NAS datasets other than
# its dedicated state and cache directories.
{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai.hermes;
  gw = cfg.gateway;

  vm = {
    inherit (gw) publicUrl vcpu mem;
    uid = 940;
    port = 9120;
    tapInterface = "hermes-vm0";
    hostAddress = "10.200.91.1";
    guestAddress = "10.200.91.2";
    subnet = "10.200.91.0/30";
    stateDir = "/tank/apps/state/hermes";
    cacheDir = "/tank/apps/cache/hermes";
    secretFile = "/etc/nix-config/hermes-op.env";
    sessionTokenFile = "/etc/nix-config/hermes-session-token";
    vmStateDir = "/var/lib/hermes-vm";
    secretsDir = "/run/hermes-vm-secrets";
  };

  vmMounts = [
    vm.stateDir
    vm.cacheDir
  ];

  prepareScript = pkgs.writeShellApplication {
    name = "hermes-vm-prepare";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssh
    ];
    text = ''
      install -d -m 0700 -o root -g root ${vm.vmStateDir}
      install -d -m 0755 -o root -g root ${vm.secretsDir}

      for key in admin_ed25519 ssh_host_ed25519_key; do
        if [ ! -f "${vm.vmStateDir}/$key" ]; then
          ssh-keygen -q -t ed25519 -N "" -C "hermes-vm-$key" -f "${vm.vmStateDir}/$key"
          chmod 0600 "${vm.vmStateDir}/$key"
        fi
      done

      printf '%s %s\n' ${vm.guestAddress} "$(cat ${vm.vmStateDir}/ssh_host_ed25519_key.pub)" \
        > ${vm.vmStateDir}/known_hosts
      chmod 0644 ${vm.vmStateDir}/known_hosts

      install -m 0400 -o ${toString vm.uid} -g ${toString vm.uid} \
        ${vm.secretFile} ${vm.secretsDir}/op.env

      if [ -f ${vm.sessionTokenFile} ]; then
        install -m 0400 -o ${toString vm.uid} -g ${toString vm.uid} \
          ${vm.sessionTokenFile} ${vm.secretsDir}/session-token
      else
        rm -f ${vm.secretsDir}/session-token
      fi

      install -m 0600 -o root -g root ${vm.vmStateDir}/ssh_host_ed25519_key ${vm.secretsDir}/ssh_host_ed25519_key
      install -m 0644 -o root -g root ${vm.vmStateDir}/admin_ed25519.pub ${vm.secretsDir}/authorized_keys
    '';
  };

  networkUpScript = pkgs.writeShellApplication {
    name = "hermes-vm-network-up";
    runtimeInputs = [ pkgs.iproute2 ];
    text = ''
      ip addr replace ${vm.hostAddress}/30 dev ${vm.tapInterface}
      ip link set ${vm.tapInterface} up
      # Policy rules ahead of Tailscale's table 52 (pref 5270) keep VM WAN egress
      # and host/NAT return traffic off Mullvad exit nodes and tailscale0.
      ip rule del pref 5200 iif ${vm.tapInterface} lookup main 2>/dev/null || true
      ip rule del pref 5201 to ${vm.subnet} lookup main 2>/dev/null || true
      ip rule add pref 5200 iif ${vm.tapInterface} lookup main
      ip rule add pref 5201 to ${vm.subnet} lookup main
    '';
  };

  networkDownScript = pkgs.writeShellApplication {
    name = "hermes-vm-network-down";
    runtimeInputs = [ pkgs.iproute2 ];
    text = ''
      ip rule del pref 5200 iif ${vm.tapInterface} lookup main 2>/dev/null || true
      ip rule del pref 5201 to ${vm.subnet} lookup main 2>/dev/null || true
    '';
  };

  adminHelper = pkgs.writeShellApplication {
    name = "hermes-vm";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssh
      pkgs.systemd
    ];
    text = ''
      if [ "$(id -u)" -ne 0 ]; then
        echo "Run as root: sudo hermes-vm [shell|restart|status|<hermes args...>]" >&2
        exit 1
      fi

      ssh_args=(
        -o BatchMode=yes
        -o IdentitiesOnly=yes
        -o StrictHostKeyChecking=yes
        -o UserKnownHostsFile=${vm.vmStateDir}/known_hosts
        -o ConnectTimeout=5
        -i ${vm.vmStateDir}/admin_ed25519
      )
      [ -t 0 ] && [ -t 1 ] && ssh_args+=(-t)

      case "''${1:-}" in
        "")
          echo "Usage: sudo hermes-vm [shell|restart|status|<hermes args...>]" >&2
          exit 2
          ;;
        restart) exec systemctl restart microvm@hermes.service ;;
        status)
          systemctl status microvm@hermes.service --no-pager || true
          if systemctl is-active --quiet microvm@hermes.service; then
            echo ""
            exec ssh "''${ssh_args[@]}" hermes@${vm.guestAddress} "hermes-vm-exec gateway status"
          fi
          ;;
        shell) exec ssh "''${ssh_args[@]}" hermes@${vm.guestAddress} "hermes-vm-exec --shell" ;;
        *)
          quoted=""
          for arg in "$@"; do
            quoted+=" $(printf '%q' "$arg")"
          done
          exec ssh "''${ssh_args[@]}" hermes@${vm.guestAddress} "hermes-vm-exec$quoted"
          ;;
      esac
    '';
  };
in
{
  options.my.ai.hermes.gateway = {
    enable = lib.mkEnableOption "always-on Hermes Agent gateway in an isolated NixOS MicroVM";

    publicUrl = lib.mkOption {
      type = lib.types.str;
      example = "https://hermes.ostrich-rigel.ts.net";
      description = "External HTTPS URL serving the Hermes gateway Webapp via Tailscale Services.";
    };

    vcpu = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = "Virtual CPU cores allocated to the Hermes MicroVM.";
    };

    mem = lib.mkOption {
      type = lib.types.ints.positive;
      default = 8192;
      description = "RAM in MiB allocated to the Hermes MicroVM (with free page reporting enabled).";
    };
  };

  config = lib.mkIf gw.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = host.isNixos;
            message = "my.ai.hermes.gateway.enable requires NixOS.";
          }
          {
            assertion = config.my.tailscaleServices.enable;
            message = "my.ai.hermes.gateway.enable requires my.tailscaleServices.enable = true.";
          }
          {
            assertion = lib.hasPrefix "https://" gw.publicUrl;
            message = "my.ai.hermes.gateway.publicUrl must be an https:// URL.";
          }
        ];
      }
      (lib.optionalAttrs host.isNixos {
        users = {
          groups.hermes.gid = vm.uid;
          users.hermes = {
            isSystemUser = true;
            inherit (vm) uid;
            group = "hermes";
            description = "Hermes Agent MicroVM state owner";
          };
        };

        microvm = {
          host.enable = true;
          vms.hermes = {
            autostart = true;
            restartIfChanged = true;
            config = import ./guest.nix {
              inherit vm;
              hermesPkg = cfg.package;
              hostStateVersion = host.stateVersion;
              timeZone = config.time.timeZone;
              mkMutableConfigPy = ../../../lib/mkMutableConfig.py;
            };
          };
        };

        networking = {
          networkmanager.unmanaged = [ "interface-name:${vm.tapInterface}" ];

          nftables.tables.hermes-vm = {
            family = "inet";
            content = ''
              chain input {
                type filter hook input priority filter - 5; policy accept;
                iifname "${vm.tapInterface}" ct state established,related accept
                iifname "${vm.tapInterface}" drop
              }

              chain forward {
                type filter hook forward priority filter; policy accept;
                oifname "${vm.tapInterface}" ct state established,related accept
                oifname "${vm.tapInterface}" drop
                iifname "${vm.tapInterface}" oifname "tailscale0" drop
                iifname "${vm.tapInterface}" meta nfproto ipv6 drop
                iifname "${vm.tapInterface}" ip daddr { 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, 240.0.0.0/4 } drop
                iifname "${vm.tapInterface}" accept
              }

              chain postrouting {
                type nat hook postrouting priority srcnat; policy accept;
                ip saddr ${vm.subnet} oifname != "tailscale0" masquerade
              }
            '';
          };
        };

        boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
        environment.systemPackages = [ adminHelper ];
        my.tailscaleServices.services.hermes.target = "http://${vm.guestAddress}:${toString vm.port}";

        systemd = {
          tmpfiles.rules = [
            "d ${vm.stateDir} 0750 hermes hermes -"
            "d ${vm.cacheDir} 0750 hermes hermes -"
            "d ${vm.vmStateDir} 0700 root root -"
            "d ${vm.secretsDir} 0755 root root -"
          ];

          services = {
            hermes-vm-prepare = {
              description = "Stage host-only secrets and SSH keys for the Hermes MicroVM";
              before = [
                "microvm-virtiofsd@hermes.service"
                "microvm@hermes.service"
              ];
              partOf = [ "microvm@hermes.service" ];
              wantedBy = [ "microvm@hermes.service" ];
              unitConfig = {
                ConditionPathExists = vm.secretFile;
                RequiresMountsFor = vmMounts;
              };
              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                ExecStart = lib.getExe prepareScript;
              };
            };

            hermes-vm-network = {
              description = "Configure TAP address and Mullvad-bypass routing for the Hermes MicroVM";
              after = [
                "microvm-tap-interfaces@hermes.service"
                "network.target"
              ];
              requires = [ "microvm-tap-interfaces@hermes.service" ];
              before = [ "microvm@hermes.service" ];
              partOf = [ "microvm@hermes.service" ];
              wantedBy = [ "microvm@hermes.service" ];
              unitConfig.ConditionPathExists = vm.secretFile;
              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                ExecStart = lib.getExe networkUpScript;
                ExecStop = lib.getExe networkDownScript;
              };
            };

            "microvm-tap-interfaces@hermes".unitConfig.ConditionPathExists = vm.secretFile;

            "microvm-virtiofsd@hermes" = {
              after = [ "hermes-vm-prepare.service" ];
              requires = [ "hermes-vm-prepare.service" ];
              unitConfig = {
                ConditionPathExists = vm.secretFile;
                RequiresMountsFor = vmMounts;
              };
            };

            "microvm@hermes" = {
              after = [
                "hermes-vm-prepare.service"
                "hermes-vm-network.service"
              ];
              requires = [
                "hermes-vm-prepare.service"
                "hermes-vm-network.service"
              ];
              unitConfig = {
                ConditionPathExists = vm.secretFile;
                RequiresMountsFor = vmMounts;
              };
            };
          };
        };
      })
    ]
  );
}
