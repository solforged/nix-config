{
  config,
  host,
  lib,
  ...
}:
let
  cfg = config.my.darwin.homebrew;
in
{
  options.my.darwin.homebrew = {
    enable = lib.mkEnableOption "declarative Homebrew via nix-homebrew for macOS apps";

    brews = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Homebrew formulae to install on this Mac.";
    };

    casks = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Homebrew casks to install on this Mac.";
    };

    onActivationCleanup = lib.mkOption {
      type = lib.types.enum [
        "none"
        "check"
        "uninstall"
        "zap"
      ];
      default = "none";
      description = "Cleanup policy for unmanaged Homebrew packages on activation.";
    };
  };

  config = lib.mkIf cfg.enable {
    nix-homebrew = {
      enable = true;
      inherit (host) user;
      autoMigrate = true;
      mutableTaps = true;
    };

    homebrew = {
      enable = true;
      inherit (cfg) brews;
      # Music Decoy: see the music-decoy LaunchAgent in desktop.nix.
      casks = cfg.casks ++ lib.optionals config.my.darwin.desktop.enable [ "music-decoy" ];
      onActivation = {
        cleanup = cfg.onActivationCleanup;
        # Casks without their own updater get patches only here, so a switch
        # upgrades whatever Homebrew has outdated.
        autoUpdate = true;
        upgrade = true;
      };
    };
  };
}
