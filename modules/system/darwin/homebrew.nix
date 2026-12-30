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
      default = "uninstall";
      description = "Cleanup policy for unmanaged Homebrew packages on activation.";
    };
  };

  config = lib.mkIf cfg.enable {
    nix-homebrew = {
      enable = true;
      inherit (host) user;
      autoMigrate = true;
      mutableTaps = true;
      # Baked into the `brew` wrapper, so manual invocations inherit them too.
      # Activation runs under sudo, hence the parallel `onActivation.extraEnv`.
      extraEnv = {
        HOMEBREW_NO_ANALYTICS = "1";
        HOMEBREW_NO_ENV_HINTS = "1";
      };
    };

    homebrew = {
      enable = true;
      inherit (cfg) brews;
      # Music Decoy: see the music-decoy LaunchAgent in desktop.nix.
      casks = cfg.casks ++ lib.optionals config.my.darwin.desktop.enable [ "music-decoy" ];
      # Upgrade even self-updating casks (stencil-tern, tinycast) on switch.
      greedyCasks = true;
      onActivation = {
        cleanup = cfg.onActivationCleanup;
        # Every switch reconciles to the Brewfile and upgrades whatever
        # Homebrew has outdated, including greedy casks.
        autoUpdate = true;
        upgrade = true;
        extraEnv = {
          HOMEBREW_NO_ANALYTICS = "1";
          HOMEBREW_NO_ENV_HINTS = "1";
        };
      };
    };
  };
}
