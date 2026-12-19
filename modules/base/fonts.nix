{
  config,
  host,
  lib,
  ...
}:
let
  cfg = config.my.fonts;
  fontCfg = config.my.theme.font;
in
{
  options.my.fonts = {
    enable = lib.mkEnableOption "cross-platform workstation fonts";
  };

  # mkMerge, not `//`: a shallow update would let the NixOS-only `fonts`
  # set replace the shared one and drop fonts.packages.
  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        fonts.packages =
          fontCfg.mono.packages
          ++ fontCfg.sans.packages
          ++ lib.optionals host.isNixos (fontCfg.serif.packages ++ fontCfg.emoji.packages);
      }
      # nix-darwin has no fonts.fontconfig, so this stays an attrset guard.
      (lib.optionalAttrs host.isNixos {
        fonts.fontconfig.defaultFonts = {
          monospace = [
            fontCfg.mono.name
            "Symbols Nerd Font"
          ];
          sansSerif = [ fontCfg.sans.name ];
          serif = [ fontCfg.serif.name ];
          emoji = [ fontCfg.emoji.name ];
        };
      })
    ]
  );
}
