{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.media;
  hmCfg = config.home-manager.users.${host.user};
  hmLib = inputs.home-manager.lib.hm;
  beetsConfig = pkgs.replaceVars ./beets.yaml {
    inherit (cfg) beetsDirectory;
  };
in
{
  imports = lib.optional host.isDarwin ./darwin.nix ++ lib.optional host.isNixos ./nixos.nix;

  options.my.media = {
    enable = lib.mkEnableOption "media CLI tools (beets, yt-dlp, ffmpeg) and NixOS desktop viewers";

    beetsDirectory = lib.mkOption {
      type = lib.types.str;
      default = if host.isDarwin then "/Volumes/Data/Media/Music" else "/mnt/codex/data/Media/Music";
      defaultText = lib.literalExpression ''if host.isDarwin then "/Volumes/Data/Media/Music" else "/mnt/codex/data/Media/Music"'';
      description = "Music library directory configured in beets.";
    };
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${host.user} = {
      home = {
        packages = [
          pkgs.beets
          pkgs.chromaprint
          pkgs.deno
          pkgs.ffmpeg
          pkgs.flac
          pkgs.yt-dlp
        ];

        activation.beetsDirs = hmLib.dag.entryAfter [ "linkGeneration" ] ''
          run mkdir -p \
            ${lib.escapeShellArg "${hmCfg.xdg.dataHome}/beets"} \
            ${lib.escapeShellArg "${hmCfg.xdg.stateHome}/beets"}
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
