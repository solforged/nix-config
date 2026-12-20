{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.tern;
  themeCfg = config.my.theme;
  hmCfg = config.home-manager.users.${host.user};
  hmLib = inputs.home-manager.lib.hm;
  mkMutableConfig = import ../../../lib/mkMutableConfig.nix { inherit hmLib lib pkgs; };

  configDir =
    if host.isDarwin then
      "${hmCfg.home.homeDirectory}/Library/Application Support/Tern"
    else
      "${hmCfg.xdg.configHome}/tern";

  themeFiles = [
    "orrery-dark.css"
    "orrery-light.css"
    "solforge-dark.css"
    "solforge-light.css"
  ];

  defaults = builtins.fromJSON (builtins.readFile ./defaults.json);
  overrides =
    builtins.fromJSON (builtins.readFile ./settings.json)
    // {
      theme_dark = "${themeCfg.name}-dark";
      theme_light = "${themeCfg.name}-light";
    }
    // lib.optionalAttrs (cfg.package != null) (
      builtins.fromJSON (builtins.readFile ./managed-settings.json)
    );
in
{
  options.my.tern = {
    enable = lib.mkEnableOption "Tern terminal package, configuration, and themes";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = pkgs.nix-config-tern;
      defaultText = lib.literalExpression "pkgs.nix-config-tern";
      description = ''
        Tern package to install, or null to use an externally managed install
        (such as self-updating /Applications/Tern.app on macOS).
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home-manager.users.${host.user} = {
          home = {
            packages = lib.optional (host.isNixos && cfg.package != null) cfg.package;

            file = lib.optionalAttrs host.isDarwin (
              builtins.listToAttrs (
                map (file: {
                  name = "Library/Application Support/Tern/themes/${file}";
                  value.source = "${themeCfg.source}/tern/${file}";
                }) themeFiles
              )
            );

            activation.ternSettings = mkMutableConfig {
              path = "${configDir}/settings.json";
              format = "json";
              inherit defaults overrides;
              mode = "644";
            };
          };

          xdg.configFile = lib.optionalAttrs host.isNixos (
            {
              "xdg-terminals.list".source = ./xdg-terminals.list;
            }
            // builtins.listToAttrs (
              map (file: {
                name = "tern/themes/${file}";
                value.source = "${themeCfg.source}/tern/${file}";
              }) themeFiles
            )
          );

          programs.zsh.profileExtra =
            lib.mkIf (host.isDarwin && cfg.package == null && config.my.zsh.enable)
              ''
                if [ -d "/Applications/Tern.app/Contents/MacOS" ]; then
                  typeset -U path PATH
                  path=("/Applications/Tern.app/Contents/MacOS" $path)
                  export PATH
                fi
              '';
        };
      }
      (lib.optionalAttrs host.isDarwin {
        # Installing via systemPackages lets nix-darwin sync Tern.app into
        # /Applications/Nix Apps/Tern.app alongside /run/current-system/sw/bin/tern.
        environment.systemPackages = lib.optional (cfg.package != null) cfg.package;
      })
      (lib.optionalAttrs host.isNixos {
        # Allow Tern remote (Plane 2, e.g. Pixel 11 Pro) over Tailscale UDP 8376.
        networking.firewall.interfaces.tailscale0.allowedUDPPorts = [ 8376 ];
      })
    ]
  );
}
