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
    // lib.optionalAttrs host.isNixos (builtins.fromJSON (builtins.readFile ./linux-settings.json));
in
{
  options.my.tern = {
    enable = lib.mkEnableOption "Tern terminal configuration, themes, and optional Linux package";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = if host.isNixos && pkgs ? nix-config-tern then pkgs.nix-config-tern else null;
      defaultText = lib.literalExpression "if host.isNixos && pkgs ? nix-config-tern then pkgs.nix-config-tern else null";
      description = ''
        Tern package to install. Defaults to null on macOS (self-updating
        /Applications/Tern.app) and non-x86_64 Linux hosts, and to
        pkgs.nix-config-tern on x86_64-linux NixOS hosts.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home-manager.users.${host.user} = {
          home = {
            packages = lib.optional (cfg.package != null) cfg.package;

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

          programs.zsh.profileExtra = lib.mkIf (host.isDarwin && config.my.zsh.enable) ''
            if [ -d "/Applications/Tern.app/Contents/MacOS" ]; then
              typeset -U path PATH
              path=("/Applications/Tern.app/Contents/MacOS" $path)
              export PATH
            fi
          '';
        };
      }
      (lib.optionalAttrs host.isNixos {
        # Allow Tern remote (Plane 2, e.g. Pixel 11 Pro) over Tailscale UDP 8376.
        networking.firewall.interfaces.tailscale0.allowedUDPPorts = [ 8376 ];
      })
    ]
  );
}
