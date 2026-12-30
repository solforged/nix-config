{
  inputs,
  lib,
  pkgs,
  ...
}:
{
  options.my.theme = {
    name = lib.mkOption {
      type = lib.types.enum [
        "orrery"
        "solforge"
      ];
      default = "orrery";
      description = "Active Solforge/Orrery theme family shared across themed tool modules.";
    };

    source = lib.mkOption {
      type = lib.types.path;
      default = inputs.solforge-theme;
      defaultText = lib.literalExpression "inputs.solforge-theme";
      description = "Source tree providing native Orrery and Solforge theme files.";
    };

    font = {
      mono = {
        name = lib.mkOption {
          type = lib.types.str;
          default = "Ioskeley Mono Term";
          description = "Primary monospace font family name (matches Tern's bundled default).";
        };

        packages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [
            pkgs.ioskeley-mono.term
            pkgs.nerd-fonts.symbols-only
          ];
          description = "Monospace and symbol font packages installed when my.fonts is enabled.";
        };

        size = lib.mkOption {
          type = lib.types.ints.positive;
          default = 12;
          description = "Default monospace font size in pt/px.";
        };

        ligatures = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether monospace font ligatures are enabled by default.";
        };
      };

      sans = {
        name = lib.mkOption {
          type = lib.types.str;
          default = "Geist";
          description = "Primary sans-serif UI font family name (matches Tern's bundled default).";
        };

        packages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ pkgs.geist-font ];
          description = "Sans-serif font packages installed when my.fonts is enabled.";
        };
      };

      serif = {
        name = lib.mkOption {
          type = lib.types.str;
          default = "Noto Serif";
          description = "Primary serif font family name.";
        };

        packages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ pkgs.noto-fonts ];
          description = "Serif and broad Unicode fallback font packages installed on NixOS when my.fonts is enabled.";
        };
      };

      emoji = {
        name = lib.mkOption {
          type = lib.types.str;
          default = "Noto Color Emoji";
          description = "Primary emoji font family name.";
        };

        packages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ pkgs.noto-fonts-color-emoji ];
          description = "Emoji font packages installed on NixOS when my.fonts is enabled.";
        };
      };
    };
  };
}
