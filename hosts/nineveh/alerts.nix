# Push-only hardware and service health alerts via nineveh's local ntfy-sh
# instance (topic: nineveh-alerts, subscribed on neos).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  ntfyUrl = "http://127.0.0.1:${toString config.my.bullaHub.ntfy.port}/nineveh-alerts";

  ntfySend = pkgs.writeShellApplication {
    name = "nineveh-ntfy-send";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      title="''${1:-nineveh alert}"
      priority="''${2:-high}"
      tags="''${3:-warning}"
      body=$(cat)
      curl -fsS --max-time 10 \
        -H "Title: $title" \
        -H "Priority: $priority" \
        -H "Tags: $tags" \
        --data-binary "$body" \
        ${lib.escapeShellArg ntfyUrl} >/dev/null || true
    '';
  };

  zedNotify = pkgs.writeShellApplication {
    name = "nineveh-zed-notify";
    runtimeInputs = [ ntfySend ];
    text = ''
      subject="''${1:-nineveh ZFS event}"
      nineveh-ntfy-send "nineveh ZFS: $subject" "urgent" "floppy_disk,warning"
    '';
  };

  smartdNotify = pkgs.writeShellApplication {
    name = "nineveh-smartd-notify";
    runtimeInputs = [ ntfySend ];
    text = ''
      subject="''${SMARTD_SUBJECT:-SMART alert on ''${SMARTD_DEVICE:-unknown}}"
      {
        printf 'Device: %s\n' "''${SMARTD_DEVICE:-unknown}"
        printf 'Type: %s\n' "''${SMARTD_FAILTYPE:-unknown}"
        printf '%s\n' "''${SMARTD_MESSAGE:-no details}"
      } | nineveh-ntfy-send "nineveh SMART: $subject" "urgent" "hard_drive,rotating_light"
    '';
  };

  eccCheck = pkgs.writeShellApplication {
    name = "nineveh-ecc-check";
    runtimeInputs = [
      ntfySend
      pkgs.coreutils
    ];
    text = ''
      state_file="/run/nineveh-ecc-state"
      corrected_total=0
      uncorrected_total=0

      for mc in /sys/devices/system/edac/mc/mc*; do
        [ -d "$mc" ] || continue
        corrected=$(cat "$mc/ce_count" 2>/dev/null || echo 0)
        uncorrected=$(cat "$mc/ue_count" 2>/dev/null || echo 0)
        corrected_total=$((corrected_total + corrected))
        uncorrected_total=$((uncorrected_total + uncorrected))
      done

      prev_corrected=0
      prev_uncorrected=0
      if [ -f "$state_file" ]; then
        read -r prev_corrected prev_uncorrected < "$state_file" || true
      fi

      printf '%s %s\n' "$corrected_total" "$uncorrected_total" > "$state_file"

      if [ "$uncorrected_total" -gt "$prev_uncorrected" ]; then
        printf 'Uncorrected ECC errors increased: %s -> %s (corrected total: %s)\n' "$prev_uncorrected" "$uncorrected_total" "$corrected_total" \
          | nineveh-ntfy-send "nineveh ECC: UNCORRECTED memory error" "urgent" "rotating_light,memory"
      elif [ "$corrected_total" -gt "$prev_corrected" ]; then
        printf 'Corrected ECC errors increased: %s -> %s (uncorrected total: %s)\n' "$prev_corrected" "$corrected_total" "$uncorrected_total" \
          | nineveh-ntfy-send "nineveh ECC: corrected memory error" "high" "warning,memory"
      fi
    '';
  };

  unitFailNotify = pkgs.writeShellApplication {
    name = "nineveh-unit-fail-notify";
    runtimeInputs = [
      ntfySend
      pkgs.systemd
    ];
    text = ''
      unit="''${1:-unknown}"
      journalctl -u "$unit" -n 20 --no-pager 2>&1 \
        | nineveh-ntfy-send "nineveh unit failed: $unit" "high" "rotating_light"
    '';
  };

  monitoredUnits = [
    "atticd"
    "audiobookshelf"
    "bazarr"
    "bulla-hub"
    "filebrowser"
    "immich-server"
    "jellyfin"
    "kavita"
    "lidarr"
    "microvm@hermes"
    "navidrome"
    "nix-config-auto-update"
    "postgresql"
    "postgresqlBackup"
    "prowlarr"
    "qbittorrent"
    "radarr"
    "sanoid"
    "seerr"
    "sonarr"
    "syncthing"
    "tailscaled-set"
  ]
  ++ lib.optional config.my.ai.hermes.gateway.nota.enable "hermes-wiki-sync";
in
{
  services = {
    zfs.zed.settings = {
      ZED_EMAIL_PROG = lib.getExe zedNotify;
      ZED_EMAIL_OPTS = "@SUBJECT@";
      ZED_EMAIL_ADDR = [ "nineveh-alerts" ];
      ZED_NOTIFY_VERBOSE = false;
      ZED_NOTIFY_INTERVAL_SECS = 3600;
    };

    smartd = {
      notifications = {
        mail.enable = false;
        wall.enable = false;
        x11.enable = false;
        systembus-notify.enable = false;
      };
      defaults.autodetected = "-a -o on -s (S/../.././02|L/../../7/04) -m <nomailer> -M exec ${lib.getExe smartdNotify}";
    };
  };

  systemd = {
    services = {
      "nineveh-alert@" = {
        description = "Send ntfy failure alert for %i";
        after = [ "ntfy-sh.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${lib.getExe unitFailNotify} %i";
        };
      };

      nineveh-ecc-check = {
        description = "Check EDAC ECC memory error counters and alert via ntfy";
        after = [ "ntfy-sh.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe eccCheck;
        };
      };
    }
    // lib.genAttrs monitoredUnits (_: {
      unitConfig.OnFailure = [ "nineveh-alert@%n.service" ];
    });

    timers.nineveh-ecc-check = {
      description = "Periodic EDAC ECC memory error check";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "5min";
        OnUnitActiveSec = "15min";
        Persistent = true;
      };
    };
  };
}
