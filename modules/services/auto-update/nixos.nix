{
  config,
  lib,
  ...
}:
let
  cfg = config.my.autoUpdate;
in
{
  config = lib.mkIf cfg.enable {
    systemd = {
      services.nix-config-auto-update = {
        description = "Pull and apply signed nix-config updates";
        # The updater runs the switch that would otherwise restart or stop it.
        restartIfChanged = false;
        unitConfig.X-StopOnRemoval = false;
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        path = [
          "/run/current-system/sw"
          config.nix.package
        ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe cfg._package;
          StateDirectory = "nix-config-auto-update";
          StateDirectoryMode = "0755";
        };
      };

      timers.nix-config-auto-update = {
        description = "Periodic signed nix-config update check";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "5m";
          OnUnitActiveSec = "${toString cfg.intervalSeconds}s";
          RandomizedDelaySec = "120s";
          Persistent = true;
        };
      };
    };
  };
}
