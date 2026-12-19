{
  config,
  lib,
  ...
}:
let
  cfg = config.my.darwin.headless;
in
{
  options.my.darwin.headless = {
    enable = lib.mkEnableOption "always-on headless macOS power and recovery settings";
  };

  config = lib.mkIf cfg.enable {
    power = {
      restartAfterPowerFailure = true;
      restartAfterFreeze = true;
      sleep = {
        computer = "never";
        display = "never";
        harddisk = "never";
        allowSleepByPowerButton = false;
      };
    };

    # Apply pmset settings that nix-darwin's power module (systemsetup) does not expose.
    system.activationScripts.power.text = lib.mkAfter ''
      pmset_caps="$(/usr/bin/pmset -g cap 2>/dev/null || true)"
      for kv in \
        "displaysleep:0" \
        "womp:1" \
        "powernap:0" \
        "standby:0" \
        "sleep:0" \
        "disksleep:0" \
        "autorestart:1"
      do
        key="''${kv%%:*}"
        val="''${kv#*:}"
        if printf '%s\n' "$pmset_caps" | /usr/bin/grep -Eq "^[[:space:]]*''${key}$"; then
          /usr/bin/pmset -a "$key" "$val"
        fi
      done
    '';
  };
}
