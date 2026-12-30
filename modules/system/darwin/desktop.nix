{
  config,
  hmLib,
  host,
  lib,
  ...
}:
let
  cfg = config.my.darwin.desktop;
  skhdBin = lib.getExe config.services.skhd.package;

  summon = key: command: ''leader < ${key} : ${skhdBin} -k "escape"; ${command}'';
  skhdKey = key: if key == lib.toLower key then key else "shift - ${lib.toLower key}";
  # AppleScript string literals accept JSON's escapes, keeping the command on one line.
  referenceDialog = ''display dialog ${builtins.toJSON config.my.summon.reference} with title "Summon shortcuts" buttons {"Close"} default button "Close"'';

  skhdConfig = lib.concatStringsSep "\n" (
    [
      "# CapsLock (mapped to F13 by hidutil) modal app-summon leader."
      ":: default"
      ":: leader @"
      ""
      "f13 ; leader"
      "leader < escape ; default"
      "leader < f13 ; default"
      "leader < ctrl - c ; default"
      ""
    ]
    ++ map (
      app: summon (skhdKey app.key) "/usr/bin/open -a ${lib.escapeShellArg app.mac}"
    ) config.my.summon.apps
    # shift - 0x2C is `?`.
    ++ [
      (summon "shift - 0x2C" "/usr/bin/osascript -e 'tell me to activate' -e ${lib.escapeShellArg referenceDialog}")
    ]
  );
in
{
  options.my.darwin.desktop = {
    enable = lib.mkEnableOption "macOS interactive desktop defaults, CapsLock-to-F13 hidutil mapping, and skhd leader";
  };

  config = lib.mkIf cfg.enable {
    my.summon.enable = true;

    launchd.user.agents.skhd.serviceConfig = {
      StandardOutPath = "${config.hm.xdg.stateHome}/skhd.log";
      StandardErrorPath = "${config.hm.xdg.stateHome}/skhd.log";
    };

    services.skhd = {
      enable = true;
      inherit skhdConfig;
    };

    hm = {
      home.activation.ensureScreenshotsDir = hmLib.dag.entryAfter [ "writeBoundary" ] ''
        run mkdir -p "${host.home}/Pictures/screenshots"
      '';

      # Music Decoy (cask: homebrew.nix) impersonates Music (bundle id
      # com.apple.Music) so rcd routes Play/Pause to it instead of launching
      # the real Music app when nothing is playing. Unlike disabling rcd,
      # media keys keep working for other players. It blocks manual Music
      # launches too; quit it with `killall 'Music Decoy'` to use Music.
      # Declared as a Home Manager agent so Login Items shows
      # `nix-config-music-decoy` instead of opaque `open`.
      launchd.agents.music-decoy = lib.mkIf config.my.darwin.homebrew.enable {
        enable = true;
        config = {
          ProgramArguments = [
            "/usr/bin/open"
            "-a"
            "Music Decoy"
          ];
          RunAtLoad = true;
          LimitLoadToSessionType = "Aqua";
        };
      };
    };

    system = {
      activationScripts = {
        # Map Caps Lock (0x700000039) to F13 (0x700000068) and clear macOS's
        # built-in Caps Lock tap delay without Karabiner. Runs inside
        # `activationScripts.keyboard` (invoked as root at every boot by
        # `org.nixos.activate-system` and on every switch), avoiding a separate
        # root LaunchDaemon.
        keyboard.text = lib.mkAfter ''
          echo "configuring Caps Lock to F13..." >&2
          /usr/bin/hidutil property --set '{"CapsLockDelayOverride":0,"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":0x700000039,"HIDKeyboardModifierMappingDst":0x700000068}]}' > /dev/null
        '';

        # Suppress "Disk Not Ejected Properly" when a removable disk is unplugged
        # without ejecting. No supported GUI toggle; DiskArbitrationd honors
        # this system-wide preference. Restart it so the new value takes effect.
        # nix-darwin ignores activation scripts under names of our own.
        postActivation.text = ''
          if ! /usr/bin/defaults read /Library/Preferences/SystemConfiguration/com.apple.DiskArbitration.diskarbitrationd.plist DADisableEjectNotification 2>/dev/null | /usr/bin/grep -Eqx '^(YES|1)$'; then
            /usr/bin/defaults write /Library/Preferences/SystemConfiguration/com.apple.DiskArbitration.diskarbitrationd.plist DADisableEjectNotification -bool YES
            /usr/bin/pkill diskarbitrationd || true
          fi
        '';
      };

      defaults = {
        NSGlobalDomain = {
          KeyRepeat = 1;
          InitialKeyRepeat = 10;
          ApplePressAndHoldEnabled = false;
          AppleKeyboardUIMode = 3;
          AppleShowAllExtensions = true;
          NSAutomaticCapitalizationEnabled = false;
          NSAutomaticDashSubstitutionEnabled = false;
          NSAutomaticPeriodSubstitutionEnabled = false;
          NSAutomaticQuoteSubstitutionEnabled = false;
          NSAutomaticSpellingCorrectionEnabled = false;
        };

        finder = {
          AppleShowAllFiles = true;
          ShowPathbar = true;
          ShowStatusBar = true;
          FXDefaultSearchScope = "SCcf";
          FXPreferredViewStyle = "Nlsv";
          FXEnableExtensionChangeWarning = false;
          _FXSortFoldersFirst = true;
        };

        desktopservices = {
          DSDontWriteNetworkStores = true;
          DSDontWriteUSBStores = true;
        };

        dock = {
          autohide = true;
          autohide-delay = 0.0;
          autohide-time-modifier = 0.0;
          show-recents = false;
          orientation = "bottom";
          tilesize = 36;
          mru-spaces = false;
          minimize-to-application = true;
        };

        trackpad = {
          Clicking = true;
          TrackpadRightClick = true;
        };

        screencapture = {
          location = "${host.home}/Pictures/screenshots";
          disable-shadow = true;
          type = "png";
        };
      };
    };
  };
}
