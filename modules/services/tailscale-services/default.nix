# Declarative Tailscale Services (svc:*) HTTPS reverse proxies.
# Uses `tailscale serve --bg --service=svc:<name> --https=<port> <target>` so
# Tailscale terminates Let's Encrypt TLS at L7 and reverse-proxies plain HTTP
# (with X-Forwarded-* headers and WebSockets) to local loopback backends.
{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.tailscaleServices;

  validName = name: builtins.match "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" name != null;
  validTarget =
    target:
    lib.hasPrefix "http://" target
    || lib.hasPrefix "https://" target
    || lib.hasPrefix "https+insecure://" target
    || lib.hasPrefix "unix:" target;

  manifest = lib.mapAttrs' (
    name: svc:
    lib.nameValuePair "svc:${name}" {
      inherit (svc) port target;
    }
  ) cfg.services;

  manifestFile = pkgs.writeText "tailscale-services.json" (builtins.toJSON manifest);

  syncScript = pkgs.writeShellApplication {
    name = "nix-config-tailscale-services-sync";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.tailscale
    ];
    text = ''
      manifest=${lib.escapeShellArg manifestFile}

      ready=0
      for _ in $(seq 1 30); do
        if tailscale status --json 2>/dev/null | jq -e '.BackendState == "Running"' >/dev/null; then
          ready=1
          break
        fi
        sleep 1
      done
      if [ "$ready" -ne 1 ]; then
        echo "tailscaled is not in Running state after 30s" >&2
        exit 1
      fi

      # Clear stale svc:* entries removed from Nix without touching node-level serve.
      while IFS= read -r existing; do
        [ -z "$existing" ] && continue
        if ! jq -e --arg svc "$existing" 'has($svc)' "$manifest" >/dev/null; then
          tailscale serve clear "$existing"
        fi
      done < <(tailscale serve status --json | jq -r '.Services // {} | keys[]')

      while IFS=$'\t' read -r svc port target; do
        [ -z "$svc" ] && continue
        tailscale serve --bg --service="$svc" --https="$port" "$target"
      done < <(jq -r 'to_entries[] | [.key, (.value.port | tostring), .value.target] | @tsv' "$manifest")
    '';
  };
in
{
  options.my.tailscaleServices = {
    enable = lib.mkEnableOption "declarative Tailscale Services (svc:*) HTTPS reverse proxies";

    services = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            port = lib.mkOption {
              type = lib.types.port;
              default = 443;
              description = "External HTTPS port exposed on the Tailscale Service TailVIP.";
            };

            target = lib.mkOption {
              type = lib.types.str;
              example = "http://127.0.0.1:8096";
              description = "Local backend URL or Unix socket reverse-proxied by tailscaled.";
            };
          };
        }
      );
      default = { };
      description = "Tailscale Services to publish, keyed by service shortname without the `svc:` prefix.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = host.isNixos;
            message = "my.tailscaleServices is supported only on NixOS hosts.";
          }
          {
            assertion = config.my.tailscale.mode == "daemon";
            message = "my.tailscaleServices requires my.tailscale.mode = \"daemon\".";
          }
          {
            assertion = lib.all validName (builtins.attrNames cfg.services);
            message = "my.tailscaleServices.services keys must be lowercase DNS labels without the svc: prefix.";
          }
          {
            assertion = lib.all (svc: validTarget svc.target) (builtins.attrValues cfg.services);
            message = "my.tailscaleServices targets must start with http://, https://, https+insecure://, or unix:.";
          }
        ];
      }
      (lib.optionalAttrs host.isNixos {
        systemd.services.tailscale-services-sync = {
          description = "Reconcile declarative Tailscale Services (svc:*) handlers";
          after = [
            "network-online.target"
            "tailscaled.service"
          ];
          wants = [
            "network-online.target"
            "tailscaled.service"
          ];
          wantedBy = [ "multi-user.target" ];
          restartTriggers = [ manifestFile ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = lib.getExe syncScript;
          };
        };
      })
    ]
  );
}
