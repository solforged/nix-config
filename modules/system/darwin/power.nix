{
  config,
  lib,
  ...
}:
let
  cfg = config.my.darwin.power;
  mode = cfg.alwaysOn;
  acOnly = mode == "ac";
  pmsetFlags = if acOnly then "-c" else "-a";
  # Apply pmset settings that nix-darwin's power module (systemsetup) does not expose.
  pmsetSettings = [
    "displaysleep:0"
    "womp:1"
    "powernap:0"
    "standby:0"
    "sleep:0"
    "disksleep:0"
    "autorestart:1"
  ];
in
{
  options.my.darwin.power.alwaysOn = lib.mkOption {
    type = lib.types.enum [
      "off"
      "ac"
      "all"
    ];
    default = "off";
    description = ''
      Keep the Mac awake using power-management settings.

      `"ac"` applies the pmset settings only on charger power, leaves battery
      sleep behavior unchanged, and holds a `caffeinate -s` assertion so the
      machine stays awake on AC. `"all"` applies the settings on every power
      source and configures recovery settings for headless, always-on Macs.
    '';
  };

  config = lib.mkIf (mode != "off") {
    power = lib.optionalAttrs (!acOnly) {
      restartAfterPowerFailure = true;
      restartAfterFreeze = true;
      sleep = {
        computer = "never";
        display = "never";
        harddisk = "never";
        allowSleepByPowerButton = false;
      };
    };

    system.activationScripts.power.text = lib.mkAfter ''
      pmset_caps="$(/usr/bin/pmset -g cap 2>/dev/null || true)"
      for kv in ${lib.concatMapStringsSep " " lib.escapeShellArg pmsetSettings}; do
        key="''${kv%%:*}"
        val="''${kv#*:}"
        if printf '%s\n' "$pmset_caps" | /usr/bin/grep -Eq "^[[:space:]]*''${key}$"; then
          /usr/bin/pmset ${pmsetFlags} "$key" "$val"
        fi
      done
    '';

    launchd.daemons = lib.optionalAttrs acOnly {
      nix-config-power-ac = {
        # Uses a script so launchd.nix wraps it with a `nix-config-power-ac`
        # trampoline instead of showing bare `caffeinate` in Login Items.
        script = "exec /usr/bin/caffeinate -s";
        serviceConfig = {
          KeepAlive = true;
          RunAtLoad = true;
          ProcessType = "Background";
        };
      };
    };
  };
}
