{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.media;
  themeCfg = config.my.theme;
  mono = themeCfg.font.mono;
  workstationEnabled = config.my.nixos.workstation.enable or false;

  dark = builtins.fromTOML (
    builtins.readFile "${themeCfg.source}/omarchy/${themeCfg.name}-dark/colors.toml"
  );
  hex = lib.removePrefix "#";
in
{
  config = lib.mkIf cfg.enable {
    home-manager.users.${host.user} = {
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

        imv = {
          enable = true;
          settings.options.background = hex dark.background;
        };

        zathura = {
          enable = true;
          options = {
            selection-clipboard = "clipboard";
            statusbar-home-tilde = true;
            window-title-basename = true;
            font = "${mono.name} ${toString mono.size}";
            default-bg = dark.background;
            default-fg = dark.foreground;
            statusbar-bg = dark.lighter_background;
            statusbar-fg = dark.foreground;
            inputbar-bg = dark.lighter_background;
            inputbar-fg = dark.foreground;
            notification-bg = dark.lighter_background;
            notification-fg = dark.foreground;
            notification-error-bg = dark.red;
            notification-error-fg = dark.foreground;
            notification-warning-bg = dark.yellow;
            notification-warning-fg = dark.background;
            highlight-color = dark.accent;
            highlight-active-color = dark.yellow;
            completion-bg = dark.lighter_background;
            completion-fg = dark.foreground;
            completion-highlight-bg = dark.accent;
            completion-highlight-fg = dark.background;
            # Recolor stays off by default (toggle with Ctrl-r) so figures render accurately.
            recolor-lightcolor = dark.background;
            recolor-darkcolor = dark.foreground;
          };
        };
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
