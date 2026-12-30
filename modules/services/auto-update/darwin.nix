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
    launchd.daemons.nix-config-auto-update.serviceConfig = {
      # Stable profile path: a store path changes with the wrapper, and
      # nix-darwin then unloads this job in the middle of its own switch.
      ProgramArguments = [ "/run/current-system/sw/bin/nix-config-auto-update" ];
      StartInterval = cfg.intervalSeconds;
      RunAtLoad = false;
      ProcessType = "Background";
      LowPriorityIO = true;
      StandardOutPath = "/var/log/nix-config-auto-update.log";
      StandardErrorPath = "/var/log/nix-config-auto-update.log";
      EnvironmentVariables = {
        PATH = "/nix/var/nix/profiles/default/bin:/run/current-system/sw/bin:/usr/bin:/bin";
      };
    };
  };
}
