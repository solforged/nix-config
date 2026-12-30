# Applies a theme family in light or dark to everything outside the shell. Modules say
# how their app looks in my.theme.apps; every theme is built, my.theme.current points at
# the one in use, and `desktop-theme` moves it and tells what is already open.
{
  config,
  hmLib,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.nixos.workstation;
  themeCfg = config.my.theme;

  themes =
    map
      (
        theme:
        let
          slug = "${theme.family}-${theme.mode}";
        in
        theme
        // {
          inherit slug;
          palette = lib.importTOML "${themeCfg.source}/palettes/${slug}.toml";
        }
      )
      (
        lib.cartesianProduct {
          family = themeCfg.families;
          mode = [
            "dark"
            "light"
          ];
        }
      );

  # A link into the store would dangle after garbage collection.
  root = "/etc/desktop-themes";

  files = pkgs.linkFarm "desktop-themes" (
    lib.concatMap (
      theme:
      lib.mapAttrsToList (name: write: {
        name = "${theme.slug}/${name}";
        path = pkgs.writeText name (write theme);
      }) themeCfg.apps
    ) themes
  );

  # GTK 3 reloads when the theme's name changes, so each mode is a theme of its own.
  gtkThemes = pkgs.runCommand "solforge-gtk-themes" { } (
    lib.concatMapStrings (theme: ''
      dir="$out/share/themes/${theme.slug}"
      mkdir -p "$out/share/themes"
      cp -rL --no-preserve=mode \
        ${pkgs.adw-gtk3}/share/themes/adw-gtk3${lib.optionalString (theme.mode == "dark") "-dark"} "$dir"
      cat ${themeCfg.source}/gtk/${theme.slug}.css >> "$dir/gtk-3.0/gtk.css"
      cp "$dir/gtk-3.0/gtk.css" "$dir/gtk-3.0/gtk-dark.css"
    '') themes
  );

  apply = pkgs.writeShellApplication {
    name = "desktop-theme";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.dconf
    ];
    text = ''
      # desktop-theme dark|light [family [wallpaper, by its place in the list]]
      mode=$1
      family=''${2:-${themeCfg.name}}
      wallpaper=''${3:-0}
      slug=$family-$mode
      current=${lib.escapeShellArg themeCfg.current}
      look=${lib.escapeShellArg themeCfg.look}
      if [ ! -d "${root}/$slug" ]; then
        echo "desktop-theme: no theme named $slug" >&2
        exit 2
      fi

      failed=0
      try() {
        "$@" > /dev/null || { echo "desktop-theme: failed: $*" >&2; failed=1; }
      }

      mkdir -p "$(dirname "$current")"
      ln -sfn "${root}/$slug" "$current.new"
      mv -T "$current.new" "$current"

      # The lock and login screens read it when they start.
      if ! { echo "$slug $wallpaper" > "$look.new" && mv "$look.new" "$look"; }; then
        echo "desktop-theme: cannot write $look" >&2
        failed=1
      fi
      try hyprctl eval "solforge_set_theme(\"$family\", \"$mode\")"
      try dconf write /org/gnome/desktop/interface/gtk-theme "'$slug'"
      ${themeCfg.onApply}
      exit "$failed"
    '';
  };

  link = name: config.hm.lib.file.mkOutOfStoreSymlink "${themeCfg.current}/${name}";
in
{
  config = lib.mkIf cfg.enable {
    environment.etc."desktop-themes".source = files;
    systemd.tmpfiles.rules = [ "d ${dirOf themeCfg.look} 0755 ${host.user} users -" ];

    my.theme.apps = {
      # GTK 4 apps read this at startup. It holds both modes, so open ones switch too.
      "gtk4.css" = theme: builtins.readFile "${themeCfg.source}/gtk/${theme.family}.css";
      # KDE apps read this at startup only.
      kdeglobals = theme: builtins.readFile "${themeCfg.source}/kde/${theme.slug}.colors";
    };

    hm = {
      home = {
        packages = [
          apply
          gtkThemes
        ];

        # Something to point at before the shell first applies a theme.
        activation.desktopTheme = hmLib.dag.entryAfter [ "writeBoundary" ] ''
          if [ ! -L ${lib.escapeShellArg themeCfg.current} ]; then
            run mkdir -p ${lib.escapeShellArg (dirOf themeCfg.current)}
            run ln -s ${root}/${themeCfg.name}-dark ${lib.escapeShellArg themeCfg.current}
          fi
        '';
      };

      xdg.configFile = {
        "gtk-4.0/gtk.css".source = link "gtk4.css";
        kdeglobals.source = link "kdeglobals";
      };
    };
  };
}
