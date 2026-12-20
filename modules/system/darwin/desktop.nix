{
  config,
  host,
  inputs,
  lib,
  ...
}:
let
  cfg = config.my.darwin.desktop;
  hmCfg = config.home-manager.users.${host.user};
  hmLib = inputs.home-manager.lib.hm;
  skhdBin = lib.getExe config.services.skhd.package;

  summon =
    key: app: ''leader < ${key} : ${skhdBin} -k "escape"; /usr/bin/open -a ${lib.escapeShellArg app}'';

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
    ++ lib.optional config.my.tern.enable (
      summon "t" (if config.my.tern.package != null then "/Applications/Nix Apps/Tern.app" else "Tern")
    )
    ++ lib.optional config.my.ghostty.enable (summon "shift - t" "Ghostty")
    ++ lib.optional config.my.workstationApps.enable (summon "b" "Brave Browser")
    ++ lib.optional (config.my.workstationApps.enable && config.my.workstationApps.personal) (
      summon "n" "Obsidian"
    )
    ++ lib.optional (config.my.workstationApps.enable && config.my.workstationApps.personal) (
      summon "c" "Signal"
    )
    ++ lib.optional config.my.onePassword.desktop (summon "o" "1Password")
    ++ [ (summon "f" "Finder") ]
    ++ lib.optional config.my.gaming.enable (summon "s" "Steam")
  );
in
{
  options.my.darwin.desktop = {
    enable = lib.mkEnableOption "macOS interactive desktop defaults, CapsLock-to-F13 hidutil mapping, and skhd leader";
  };

  config = lib.mkIf cfg.enable {
    # Map Caps Lock (0x700000039) to F13 (0x700000068) and clear macOS's
    # built-in Caps Lock tap delay without Karabiner. Runs as a root
    # LaunchDaemon so macOS 14.2+ accepts UserKeyMapping without TCC friction.
    launchd = {
      daemons.nix-config-capslock-f13.serviceConfig = {
        ProgramArguments = [
          "/usr/bin/hidutil"
          "property"
          "--set"
          ''{"CapsLockDelayOverride":0,"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":0x700000039,"HIDKeyboardModifierMappingDst":0x700000068}]}''
        ];
        RunAtLoad = true;
        StandardOutPath = "/var/log/nix-config-capslock-f13.log";
        StandardErrorPath = "/var/log/nix-config-capslock-f13.log";
      };

      user.agents.skhd.serviceConfig = {
        StandardOutPath = "${hmCfg.xdg.stateHome}/skhd.log";
        StandardErrorPath = "${hmCfg.xdg.stateHome}/skhd.log";
      };
    };

    services.skhd = {
      enable = true;
      inherit skhdConfig;
    };

    home-manager.users.${host.user}.home.activation.ensureScreenshotsDir =
      hmLib.dag.entryAfter [ "writeBoundary" ]
        ''
          run mkdir -p "${host.home}/Pictures/screenshots"
        '';

    system.defaults = {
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
}
