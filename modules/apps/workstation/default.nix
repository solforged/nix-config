{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.workstationApps;

  # Electron does not infer gnome-libsecret under standalone Hyprland sessions;
  # symlinkJoin avoids rebuilding signal-desktop from source.
  signalDesktop = pkgs.symlinkJoin {
    name = "signal-desktop";
    paths = [ pkgs.signal-desktop ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram "$out/bin/signal-desktop" \
        --add-flags "--password-store=gnome-libsecret"
    '';
  };
in
{
  options.my.workstationApps = {
    enable = lib.mkEnableOption "cross-platform desktop workstation applications";

    personal = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Install personal desktop applications (Obsidian and Signal).";
    };

    braveFlags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Command-line flags for Brave on NixOS. On macOS, Homebrew's Brave starts without any.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      (lib.optionalAttrs host.isDarwin {
        assertions = [
          {
            assertion = config.my.darwin.homebrew.enable;
            message = "my.workstationApps on macOS requires my.darwin.homebrew.enable = true.";
          }
        ];

        my.darwin.homebrew.casks = [
          "brave-browser"
        ]
        ++ lib.optionals cfg.personal [
          "obsidian"
          "signal"
        ];
      })
      (lib.optionalAttrs host.isNixos {
        hm.home.packages = [
          (pkgs.brave.override { commandLineArgs = lib.concatStringsSep " " cfg.braveFlags; })
        ]
        ++ lib.optionals cfg.personal [
          pkgs.obsidian
          signalDesktop
        ];
      })
    ]
  );
}
