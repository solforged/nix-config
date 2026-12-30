# Render solforge-theme plates to high-resolution light/dark PNG images in Nix and
# pack appearance-linked HEICs via macOS ImageIO at activation time (sandbox-safe).
{
  config,
  hmLib,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.darwin.wallpaper;
  themeCfg = config.my.theme;

  fontsConf = pkgs.makeFontsConf {
    fontDirectories = [ pkgs.ioskeley-mono.term ];
  };

  renderedPlates =
    pkgs.runCommand "solforge-wallpapers-${themeCfg.name}-${toString cfg.width}"
      {
        nativeBuildInputs = [
          pkgs.librsvg
          pkgs.python3
        ];
        FONTCONFIG_FILE = fontsConf;
        PYTHONDONTWRITEBYTECODE = "1";
      }
      ''
        mkdir -p "$out"
        python3 ${./wallpaper-render.py} \
          ${themeCfg.source} \
          ${lib.escapeShellArg themeCfg.name} \
          ${lib.escapeShellArg (toString cfg.width)} \
          ${lib.escapeShellArg (if cfg.plate == null then "" else cfg.plate)} \
          "$out"
      '';

  packScript = pkgs.writeShellApplication {
    name = "sync-darwin-wallpapers";
    runtimeInputs = [ pkgs.coreutils ];
    runtimeEnv = {
      RENDERED_DIR = "${renderedPlates}";
      WALLPAPERS_DIR = "${host.home}/Pictures/wallpapers";
      SWIFT_HELPER = "${./mkheic.swift}";
      SEED_KEY = if cfg.plate == null then "" else "${themeCfg.name}-${cfg.plate}";
      DESKTOPPR = lib.getExe pkgs.desktoppr;
    };
    text = builtins.readFile ./wallpaper-sync.sh;
  };
in
{
  options.my.darwin.wallpaper = {
    enable = lib.mkEnableOption "macOS appearance-linked HEIC wallpapers built from solforge-theme";

    plate = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "fucina";
      description = "Plate name seeded once via desktoppr into ~/Pictures/wallpapers; set null to install the HEICs without setting the active wallpaper.";
    };

    width = lib.mkOption {
      type = lib.types.ints.positive;
      default = 5120;
      description = "Rendered PNG width in pixels for the 16:9 SVG plates (5120 matches Studio Display natively).";
    };
  };

  config = lib.mkIf cfg.enable {
    hm.home.activation.darwinWallpapers = hmLib.dag.entryAfter [ "writeBoundary" ] ''
      run ${lib.getExe packScript}
    '';
  };
}
