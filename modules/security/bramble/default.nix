{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.bramble;
in
{
  options.my.bramble = {
    enable = lib.mkEnableOption "Bramble local-first P2P password manager";

    cli.enable = lib.mkEnableOption "Bramble command-line client";
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.cli.enable {
      hm.home.packages = [ pkgs.nix-config-bramble-cli ];
    })
    (lib.mkIf cfg.enable (
      lib.mkMerge [
        (lib.optionalAttrs host.isDarwin {
          assertions = [
            {
              assertion = config.my.darwin.homebrew.enable;
              message = "my.bramble on macOS requires my.darwin.homebrew.enable = true.";
            }
          ];

          my.darwin.homebrew.casks = [ "bramble" ];
        })
        (lib.optionalAttrs host.isNixos {
          hm.home.packages = [ inputs.bramble.packages.${host.system}.bramble ];
        })
      ]
    ))
  ];
}
