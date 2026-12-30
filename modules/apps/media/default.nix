{
  config,
  hmLib,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.media;
  beetsConfig = pkgs.replaceVars ./beets.yaml {
    inherit (cfg) beetsDirectory;
  };
  # beets.yaml does not use autobpm. Left on, it brings in librosa and
  # scikit-learn, which Macs then build from source.
  beets = pkgs.python3Packages.toPythonApplication (
    pkgs.python3Packages.beets.override { pluginOverrides.autobpm.enable = false; }
  );
in
{
  imports = lib.optional host.isDarwin ./darwin.nix ++ lib.optional host.isNixos ./nixos.nix;

  options.my.media = {
    enable = lib.mkEnableOption "media CLI tools (beets, yt-dlp, ffmpeg) and NixOS desktop viewers";

    beetsDirectory = lib.mkOption {
      type = lib.types.str;
      default = if host.isDarwin then "/Volumes/Data/Media/Music" else "/mnt/nineveh/data/Media/Music";
      defaultText = lib.literalExpression ''if host.isDarwin then "/Volumes/Data/Media/Music" else "/mnt/nineveh/data/Media/Music"'';
      description = "Music library directory configured in beets.";
    };
  };

  config = lib.mkIf cfg.enable {
    hm = {
      home = {
        packages = [
          beets
          pkgs.chromaprint
          pkgs.deno
          pkgs.ffmpeg
          pkgs.flac
          pkgs.yt-dlp
        ];

        activation.beetsDirs = hmLib.dag.entryAfter [ "linkGeneration" ] ''
          run mkdir -p \
            ${lib.escapeShellArg "${config.hm.xdg.dataHome}/beets"} \
            ${lib.escapeShellArg "${config.hm.xdg.stateHome}/beets"}
        '';
      };

      xdg.configFile = {
        "beets/config.yaml".source = beetsConfig;
        "yt-dlp/config".source = ./yt-dlp.conf;
        "navi/cheats/media.cheat" = lib.mkIf config.my.cli.enable {
          source = ./media.cheat;
        };
      };
    };
  };
}
