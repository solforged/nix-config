# Render solforge-theme plates to high-resolution light/dark PNG images in Nix and
# pack appearance-linked HEICs via macOS ImageIO at activation time (sandbox-safe).
{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.darwin.wallpaper;
  themeCfg = config.my.theme;
  hmLib = inputs.home-manager.lib.hm;

  wallpapersDir = "${host.home}/Pictures/wallpapers";
  desktopprBin = lib.getExe pkgs.desktoppr;

  swiftHelper = ./mkheic.swift;

  fontsConf = pkgs.makeFontsConf {
    fontDirectories = [ pkgs.ioskeley-mono.term ];
  };

  renderScript = pkgs.writeText "render-solforge-plates.py" ''
    import sys
    from pathlib import Path

    source, family, width_str, default_plate, out_dir = sys.argv[1:6]
    width = int(width_str)
    out = Path(out_dir)

    sys.path.insert(0, source)
    import drawings
    import generate

    variants = generate.FAMILIES[family]["variants"]
    plate_names = [p_slug.split("-", 1)[-1] for p_slug, *_ in drawings.PLATES]
    if default_plate and default_plate not in plate_names:
        raise SystemExit(
            f"error: unknown plate {default_plate!r}; expected one of: {', '.join(plate_names)}"
        )

    for (p_slug, plate, title, draw), name in zip(drawings.PLATES, plate_names, strict=True):
        for variant in ("light", "dark"):
            pp = generate.plate_palette(variants[variant])
            sheet = drawings.Sheet(pp, plate, title)
            draw(sheet)
            generate.render(sheet.svg(), out / f"{family}-{name}-{variant}.png", width=width)

    (out / "plates.txt").write_text("\n".join(f"{family}-{name}" for name in plate_names) + "\n")
  '';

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
        python3 ${renderScript} \
          ${themeCfg.source} \
          ${lib.escapeShellArg themeCfg.name} \
          ${lib.escapeShellArg (toString cfg.width)} \
          ${lib.escapeShellArg (if cfg.plate == null then "" else cfg.plate)} \
          "$out"
      '';

  packScript = pkgs.writeShellApplication {
    name = "sync-darwin-wallpapers";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      rendered_dir=${lib.escapeShellArg "${renderedPlates}"}
      wallpapers_dir=${lib.escapeShellArg wallpapersDir}
      swift_helper=${lib.escapeShellArg "${swiftHelper}"}
      stamp=${lib.escapeShellArg "${renderedPlates}:${swiftHelper}"}
      seed_key=${lib.escapeShellArg (if cfg.plate == null then "" else "${themeCfg.name}-${cfg.plate}")}

      mkdir -p "$wallpapers_dir"

      need_build=0
      if [ ! -f "$wallpapers_dir/.stamp" ] || [ "$(cat "$wallpapers_dir/.stamp")" != "$stamp" ]; then
          need_build=1
      else
          while IFS= read -r slug; do
              if [ ! -f "$wallpapers_dir/$slug.heic" ]; then
                  need_build=1
                  break
              fi
          done < "$rendered_dir/plates.txt"
      fi

      if [ "$need_build" -eq 1 ]; then
          # /usr/bin/swift always exists as an xcode-select stub; xcrun only
          # finds a real swift once the Command Line Tools are installed.
          if ! /usr/bin/xcrun --find swift >/dev/null 2>&1; then
              echo "error: swift (Xcode Command Line Tools) is required to build dynamic HEIC wallpapers" >&2
              exit 1
          fi

          stage="$(mktemp -d "$wallpapers_dir/.stage.XXXXXX")"
          trap 'rm -rf "$stage"' EXIT

          swift_args=()
          slugs=()
          while IFS= read -r slug; do
              slugs+=("$slug")
              swift_args+=(
                  "$rendered_dir/$slug-light.png"
                  "$rendered_dir/$slug-dark.png"
                  "$stage/$slug.heic"
              )
          done < "$rendered_dir/plates.txt"

          /usr/bin/swift "$swift_helper" "''${swift_args[@]}"

          for slug in "''${slugs[@]}"; do
              mv -f "$stage/$slug.heic" "$wallpapers_dir/$slug.heic"
          done
          printf '%s\n' "$stamp" > "$stage/.stamp"
          mv -f "$stage/.stamp" "$wallpapers_dir/.stamp"
      fi

      if [ -n "$seed_key" ]; then
          if [ ! -f "$wallpapers_dir/.seeded" ] || [ "$(cat "$wallpapers_dir/.seeded")" != "$seed_key" ]; then
              ${desktopprBin} "$wallpapers_dir/$seed_key.heic"
              printf '%s\n' "$seed_key" > "$wallpapers_dir/.seeded"
          fi
      fi
    '';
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
    home-manager.users.${host.user}.home.activation.darwinWallpapers =
      hmLib.dag.entryAfter [ "writeBoundary" ]
        ''
          run ${lib.getExe packScript}
        '';
  };
}
