{
  config,
  host,
  lib,
  ...
}:
let
  cfg = config.my.tailscale;
in
{
  config = lib.mkMerge [
    (lib.mkIf (cfg.mode == "daemon") {
      services.tailscale.enable = true;
    })
    (lib.mkIf (cfg.mode == "app") {
      assertions = [
        {
          assertion = config.my.darwin.homebrew.enable;
          message = "my.tailscale.mode = \"app\" requires my.darwin.homebrew.enable = true.";
        }
      ];

      my.darwin.homebrew.casks = [ "tailscale-app" ];

      home-manager.users.${host.user}.home.file.".local/bin/tailscale" = {
        executable = true;
        text = ''
          #!/bin/sh
          exec /Applications/Tailscale.app/Contents/MacOS/Tailscale "$@"
        '';
      };
    })
  ];
}
