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
    text = ''
      if [ ! -f /etc/ssh/ssh_host_ed25519_key ]; then
        /usr/bin/ssh-keygen -A >/dev/null
      fi

      ts=""
      for candidate in \
        /run/current-system/sw/bin/tailscale \
        /opt/homebrew/bin/tailscale \
        /Applications/Tailscale.app/Contents/MacOS/Tailscale; do
        if [ -x "$candidate" ]; then
          ts="$candidate"
          break
        fi
      done
      if [ -z "$ts" ]; then
        ts="$(command -v tailscale 2>/dev/null || true)"
      fi
      if [ -z "$ts" ]; then
        echo "tailnet-ssh: tailscale CLI not found; skipping serve setup" >&2
        exit 0
      fi

      state=""
      for _ in $(seq 1 30); do
        state="$("$ts" status --json --peers=false 2>/dev/null | jq -r '.BackendState // empty' || true)"
        case "$state" in
          Running) break ;;
          Starting | NoState | "") sleep 1 ;;
          *) break ;;
        esac
      done

      if [ "$state" != "Running" ]; then
        echo "tailnet-ssh: tailscaled state is ''${state:-unavailable}; skipping serve setup" >&2
        exit 0
      fi

      if "$ts" serve status --json 2>/dev/null | jq -e '.. | objects | select(.TCPForward? == "127.0.0.1:${toString port}")' >/dev/null 2>&1; then
        exit 0
      fi

      exec "$ts" serve --bg --yes --tcp=22 "tcp://127.0.0.1:${toString port}"
    '';
  };
in
{
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.my.tailscale.mode != "off";
        message = "my.tailnetSsh requires my.tailscale.mode to publish the listener.";
      }
    ];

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
