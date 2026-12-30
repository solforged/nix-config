# periplus, a keyboard navigation extension, built with our settings and loaded into Brave.
{
  config,
  hmLib,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.periplus;
in
{
  options.my.periplus = {
    enable = lib.mkEnableOption "the periplus keyboard navigation extension in Brave";

    settings = lib.mkOption {
      inherit (pkgs.formats.json { }) type;
      default = { };
      example = lib.literalExpression ''
        {
          scrollStep = 80;
          sites = {
            "https://bank.example/*" = "off";
            "https://mail.example/*".pageKeys = "x";
            "https://muse.ai/*" = null;
          };
          keymap.q = "tabClose";
        }
      '';
      description = ''
        Settings put over the extension's defaults (`src/config.ts`): `hintChars`, `scrollStep`, `sites`,
        and `keymap`. Entries of `sites` and `keymap` are merged one by one, and null removes one. A site is
        "off", or has `pageKeys`: its own shortcuts then come first, and those keys always go to it. The
        package build rejects settings that would not work.
      '';
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = inputs.periplus.packages.${host.system}.default.override { inherit (cfg) settings; };
      defaultText = lib.literalExpression "inputs.periplus.packages.\${host.system}.default.override { inherit (cfg) settings; }";
      description = "periplus package, providing `bin/periplus-install`.";
    };

    directory = lib.mkOption {
      type = lib.types.str;
      default = "${config.hm.xdg.dataHome}/periplus";
      defaultText = lib.literalExpression ''"''${config.hm.xdg.dataHome}/periplus"'';
      description = "Where Brave loads the extension from. It cannot be a store path: see the package's installer.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        hm.home.activation.periplus = hmLib.dag.entryAfter [ "writeBoundary" ] ''
          run ${lib.getExe cfg.package} ${lib.escapeShellArg cfg.directory}
        '';
      }
      # Homebrew's Brave starts without flags of ours; there, Load unpacked does this once.
      (lib.optionalAttrs host.isNixos {
        my.workstationApps.braveFlags = [ "--load-extension=${cfg.directory}" ];
      })
    ]
  );
}
