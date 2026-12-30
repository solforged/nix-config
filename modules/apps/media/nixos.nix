{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.media;
  themeCfg = config.my.theme;
  mono = themeCfg.font.mono;
  workstationEnabled = config.my.nixos.workstation.enable or false;

  # zathurarc setting -> palette color.
  zathuraColors = {
    default-bg = "background";
    default-fg = "foreground";
    statusbar-bg = "lighter_background";
    statusbar-fg = "foreground";
    inputbar-bg = "lighter_background";
    inputbar-fg = "foreground";
    notification-bg = "lighter_background";
    notification-fg = "foreground";
    notification-error-bg = "red";
    notification-error-fg = "background";
    notification-warning-bg = "yellow";
    notification-warning-fg = "background";
    highlight-color = "accent";
    highlight-active-color = "yellow";
    completion-bg = "lighter_background";
    completion-fg = "foreground";
    completion-highlight-bg = "accent";
    completion-highlight-fg = "background";
    # Recolor stays off by default (toggle with Ctrl-r) so figures render accurately.
    recolor-lightcolor = "background";
    recolor-darkcolor = "foreground";
  };
in
{
  config = lib.mkIf cfg.enable {
    my.theme = lib.mkIf workstationEnabled {
      apps = {
        zathura =
          { palette, ... }:
          lib.concatStrings (
            lib.mapAttrsToList (name: color: "set ${name} \"${palette.${color}}\"\n") zathuraColors
          );
        imv =
          { palette, ... }:
          ''
            [options]
            background = ${lib.removePrefix "#" palette.background}
          '';
      };
      # Either may close while it is being told.
      onApply = ''
        for viewer in $(busctl --user --no-legend list | grep -o '^org\.pwmt\.zathura\.[^ ]*' || true); do
          busctl --user call "$viewer" /org/pwmt/zathura org.pwmt.zathura SourceConfig > /dev/null || true
        done
        for viewer in "$XDG_RUNTIME_DIR"/imv-*.sock; do
          [ -S "$viewer" ] || continue
          viewer=''${viewer##*/imv-}
          imv-msg "''${viewer%.sock}" "$(sed -n 's/^background = /background /p' "$current/imv")" || true
        done
      '';
    };

    hm = {
      wayland.windowManager.hyprland.extraConfig = lib.mkIf workstationEnabled (
        lib.mkAfter ''
          -- Media window rules (modules/apps/media/nixos.nix).
          hl.window_rule({
            name = "mpv-idle-inhibit",
            match = { class = "^mpv$" },
            idle_inhibit = "fullscreen",
          })
        ''
      );

      programs = {
        mpv = {
          enable = true;
          scripts = [ pkgs.mpvScripts.mpris ];
          config = {
            hwdec = "auto-safe";
            vo = "gpu-next";
            gpu-context = "wayland";
          };
        };

        imv.enable = true;

        zathura = {
          enable = true;
          options = {
            selection-clipboard = "clipboard";
            statusbar-home-tilde = true;
            window-title-basename = true;
            font = "${mono.name} ${toString mono.size}";
          };
          extraConfig = lib.mkIf workstationEnabled "include ${themeCfg.current}/zathura";
        };
      };

      xdg.configFile."imv/config" = lib.mkIf workstationEnabled {
        source = config.hm.lib.file.mkOutOfStoreSymlink "${themeCfg.current}/imv";
      };

      xdg.mimeApps = {
        enable = true;
        defaultApplications = {
          "application/pdf" = "org.pwmt.zathura.desktop";
          "application/postscript" = "org.pwmt.zathura.desktop";
          "image/vnd.djvu" = "org.pwmt.zathura.desktop";

          "image/avif" = "imv.desktop";
          "image/bmp" = "imv.desktop";
          "image/gif" = "imv.desktop";
          "image/jpeg" = "imv.desktop";
          "image/jxl" = "imv.desktop";
          "image/png" = "imv.desktop";
          "image/svg+xml" = "imv.desktop";
          "image/tiff" = "imv.desktop";
          "image/webp" = "imv.desktop";

          "video/mp4" = "mpv.desktop";
          "video/mpeg" = "mpv.desktop";
          "video/ogg" = "mpv.desktop";
          "video/quicktime" = "mpv.desktop";
          "video/webm" = "mpv.desktop";
          "video/x-matroska" = "mpv.desktop";
          "video/x-msvideo" = "mpv.desktop";

          "audio/aac" = "mpv.desktop";
          "audio/flac" = "mpv.desktop";
          "audio/mp4" = "mpv.desktop";
          "audio/mpeg" = "mpv.desktop";
          "audio/ogg" = "mpv.desktop";
          "audio/opus" = "mpv.desktop";
          "audio/wav" = "mpv.desktop";
        };
      };
    };
  };
}
