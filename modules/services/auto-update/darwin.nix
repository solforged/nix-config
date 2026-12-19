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
      ProgramArguments = [ (lib.getExe cfg._package) ];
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
