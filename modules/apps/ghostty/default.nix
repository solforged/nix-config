{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ghostty;
  themeCfg = config.my.theme;
  mono = themeCfg.font.mono;
  hex = lib.removePrefix "#";

  mkGhosttyTheme =
    name:
    let
      c = builtins.fromTOML (builtins.readFile "${themeCfg.source}/omarchy/${name}/colors.toml");
      ansi = [
        c.darker_background
        c.red
        c.green
        c.yellow
        c.blue
        c.magenta
        c.cyan
        c.light_foreground
        c.muted
        c.bright_red
        c.bright_green
        c.bright_yellow
        c.bright_blue
        c.bright_magenta
        c.bright_cyan
        c.bright_foreground
      ];
    in
    {
      background = hex c.background;
      foreground = hex c.foreground;
      cursor-color = hex c.accent;
      selection-background = hex c.selection;
      selection-foreground = hex c.foreground;
      palette = lib.imap0 (i: color: "${toString i}=${color}") ansi;
    };

  themeNames = [
    "orrery-dark"
    "orrery-light"
    "solforge-dark"
    "solforge-light"
  ];
in
{
  options.my.ghostty = {
    enable = lib.mkEnableOption "Ghostty terminal emulator";

    fontSize = lib.mkOption {
      type = lib.types.ints.positive;
      default = mono.size;
      defaultText = lib.literalExpression "config.my.theme.font.mono.size";
      description = "Ghostty monospace font size in pt.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home-manager.users.${host.user}.programs.ghostty = {
          enable = true;
          # On macOS Ghostty installs via Homebrew cask; NixOS installs pkgs.ghostty.
          package = if host.isDarwin then null else pkgs.ghostty;
          enableZshIntegration = config.my.zsh.enable;
          themes = lib.genAttrs themeNames mkGhosttyTheme;
          settings = {
            config-file = "${./config}";
            font-family = mono.name;
            font-size = cfg.fontSize;
            theme = "dark:${themeCfg.name}-dark,light:${themeCfg.name}-light";
          }
          // lib.optionalAttrs (!mono.ligatures) {
            font-feature = [
              "-calt"
              "-liga"
              "-dlig"
            ];
          }
          // lib.optionalAttrs host.isNixos {
            gtk-toolbar-style = "flat";
            # Avoids general slowness on Hyprland (ghostty#3224).
            async-backend = "epoll";
            # Give each window its own PID so new-terminal CWD lookup resolves reliably.
            gtk-single-instance = false;
          };
        };
      }
      (lib.optionalAttrs host.isDarwin {
        assertions = [
          {
            assertion = config.my.darwin.homebrew.enable;
            message = "my.ghostty on macOS requires my.darwin.homebrew.enable = true.";
          }
        ];

        my.darwin.homebrew.casks = [ "ghostty" ];
      })
    ]
  );
}
