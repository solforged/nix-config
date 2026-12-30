# Darwin launchd hygiene:
# - Give script-based nix-darwin LaunchDaemons Data-volume trampolines so macOS
#   Login Items shows recognizable `nix-config-*` names instead of opaque `sh`,
#   while still waiting for `/nix/store` at early boot and preserving plist diff
#   reloads via the store path in ProgramArguments[1].
# - Expose `AssociatedBundleIdentifiers` on `launchd.user.agents` so BTM groups
#   app-backed agents under their parent app bundle.
# - Bootstrap and reload `LimitLoadToSessionType = "Background"` user agents in
#   `user/<uid>` on boot (via `activate-system`) and switch (via `postActivation`),
#   since nix-darwin's `launchctl load` targets `gui/<uid>` from a desktop
#   session and skips Background-only agents. Aqua+Background agents it does load
#   stay there: launchd rejects the same label in both domains.
{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  launcherDir = "/usr/local/libexec/nix-config";
  bgStateDir = "/var/db/nix-config-background-agents";
  userLaunchAgentsDir = "${host.home}/Library/LaunchAgents";

  launcherFile = pkgs.writeText "nix-config-launchd-trampoline" ''
    #!/bin/sh
    /bin/wait4path /nix/store && exec "$@"
  '';

  scriptDaemonLaunchers = lib.unique (
    lib.mapAttrsToList (_: daemon: daemon.launcherName) (
      lib.filterAttrs (_: daemon: daemon.script != "") config.launchd.daemons
    )
  );

  isBackgroundSession =
    sessionType:
    sessionType == "Background"
    || (builtins.isList sessionType && builtins.elem "Background" sessionType);

  backgroundUserAgents = lib.mapAttrsToList (_: agent: agent.serviceConfig.Label) (
    lib.filterAttrs (
      _: agent: isBackgroundSession (agent.serviceConfig.LimitLoadToSessionType or null)
    ) config.launchd.user.agents
  );
in
{
  options.launchd = {
    daemons = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { config, name, ... }:
          {
            options.launcherName = lib.mkOption {
              type = lib.types.str;
              default =
                let
                  short = if name == "nixos-vm-based-linux-builder" then "linux-builder" else name;
                in
                if lib.hasPrefix "nix-config-" short then short else "nix-config-${short}";
              description = "Executable name shown for script-based LaunchDaemons in macOS Login Items.";
            };

            config.serviceConfig.ProgramArguments = lib.mkIf (config.script != "") (
              lib.mkOverride 90 [
                "${launcherDir}/${config.launcherName}"
                "${config.command}"
              ]
            );
          }
        )
      );
    };

    user.agents = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.serviceConfig = lib.mkOption {
            type = lib.types.submodule {
              options.AssociatedBundleIdentifiers = lib.mkOption {
                type = lib.types.nullOr (lib.types.listOf lib.types.str);
                default = null;
                description = "Bundle identifiers for macOS Background Task Management attribution.";
              };
            };
          };
        }
      );
    };
  };

  config = {
    # Bootstrap Background user agents into `user/<uid>` at boot, before any
    # graphical login session exists.
    launchd.daemons.activate-system.script = lib.mkIf (backgroundUserAgents != [ ]) (
      lib.mkAfter ''
        if bg_uid="$(/usr/bin/id -u -- ${lib.escapeShellArg host.user} 2>/dev/null)"; then
          bg_labels=(${lib.concatMapStringsSep " " lib.escapeShellArg backgroundUserAgents})
          for label in "''${bg_labels[@]}"; do
            plist=${lib.escapeShellArg userLaunchAgentsDir}/"$label.plist"
            [ -f "$plist" ] || continue
            if ! /bin/launchctl print "user/$bg_uid/$label" >/dev/null 2>&1; then
              if ! out="$(/bin/launchctl bootstrap "user/$bg_uid" "$plist" 2>&1)"; then
                if ! /bin/launchctl print "user/$bg_uid/$label" >/dev/null 2>&1; then
                  printf 'activate-system: failed to bootstrap user/%s/%s: %s\n' "$bg_uid" "$label" "$out" >&2
                fi
              fi
            fi
          done
        fi
      ''
    );

    system.activationScripts = {
      # Install Data-volume trampolines before nix-darwin's `launchd` activation
      # loads any daemon plist that references them.
      extraActivation.text = lib.mkAfter (
        lib.optionalString (scriptDaemonLaunchers != [ ]) ''
          /usr/bin/install -d -m 0755 -o root -g wheel ${lib.escapeShellArg launcherDir}
          launcher_names=(${lib.concatMapStringsSep " " lib.escapeShellArg scriptDaemonLaunchers})
          for name in "''${launcher_names[@]}"; do
            target=${lib.escapeShellArg launcherDir}/"$name"
            if [ ! -f "$target" ] || [ -L "$target" ] || ! /usr/bin/cmp -s ${launcherFile} "$target"; then
              /usr/bin/install -m 0755 -o root -g wheel ${launcherFile} "$target"
            fi
          done
        ''
      );

      # After `userLaunchd` and `homebrew` finish, prune obsolete launchers and
      # reload/bootout Background user agents in `user/<uid>`.
      postActivation.text = lib.mkAfter (
        lib.optionalString (scriptDaemonLaunchers != [ ]) ''
          if [ -d ${lib.escapeShellArg launcherDir} ]; then
            for existing in ${lib.escapeShellArg launcherDir}/*; do
              [ -e "$existing" ] || continue
              base="$(/usr/bin/basename "$existing")"
              case "$base" in
                ${lib.concatMapStringsSep "|" lib.escapeShellArg scriptDaemonLaunchers}) ;;
                *) /bin/rm -f "$existing" ;;
              esac
            done
          fi
        ''
        + ''
          bg_uid="$(/usr/bin/id -u -- ${lib.escapeShellArg host.user})"
          bg_os_major="$(/usr/bin/sw_vers -productVersion | /usr/bin/cut -d. -f1)"

          nix_config_bg_bootout() {
            target="user/$bg_uid/$1"
            if /bin/launchctl print "$target" >/dev/null 2>&1; then
              if [ "$bg_os_major" -ge 26 ]; then
                /bin/launchctl bootout --wait "$target" 2>/dev/null || true
              else
                /bin/launchctl bootout "$target" 2>/dev/null || true
                /bin/sleep 1
              fi
            fi
          }
        ''
        + lib.optionalString (backgroundUserAgents != [ ]) ''
          /usr/bin/install -d -m 0755 -o root -g wheel ${lib.escapeShellArg bgStateDir}
          bg_labels=(${lib.concatMapStringsSep " " lib.escapeShellArg backgroundUserAgents})
          for label in "''${bg_labels[@]}"; do
            plist=${lib.escapeShellArg userLaunchAgentsDir}/"$label.plist"
            [ -f "$plist" ] || continue
            # nix-darwin already (re)loaded it; a second bootstrap fails with EIO.
            if /bin/launchctl print "gui/$bg_uid/$label" >/dev/null 2>&1; then
              continue
            fi
            want="$(/usr/bin/shasum -a 256 "$plist" | /usr/bin/awk '{print $1}')"
            have="$(/bin/cat ${lib.escapeShellArg bgStateDir}/"$label.sha256" 2>/dev/null || true)"
            if [ "$want" != "$have" ] || ! /bin/launchctl print "user/$bg_uid/$label" >/dev/null 2>&1; then
              echo "reloading background user service $label" >&2
              nix_config_bg_bootout "$label"
              /bin/launchctl bootstrap "user/$bg_uid" "$plist"
              printf '%s\n' "$want" > ${lib.escapeShellArg bgStateDir}/"$label.sha256"
            fi
          done
        ''
        + ''
          if [ -d ${lib.escapeShellArg bgStateDir} ]; then
            for stamp in ${lib.escapeShellArg bgStateDir}/*.sha256; do
              [ -f "$stamp" ] || continue
              old_label="$(/usr/bin/basename "$stamp" .sha256)"
              case "$old_label" in
                ${
                  if backgroundUserAgents == [ ] then
                    ''""''
                  else
                    lib.concatMapStringsSep "|" lib.escapeShellArg backgroundUserAgents
                }) ;;
                *)
                  echo "removing background user service $old_label" >&2
                  nix_config_bg_bootout "$old_label"
                  /bin/rm -f "$stamp"
                  ;;
              esac
            done
          fi
        ''
      );
    };
  };
}
