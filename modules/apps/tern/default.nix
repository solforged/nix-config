{
  config,
  host,
  lib,
  mkMutableConfig,
  pkgs,
  ...
}:
let
  cfg = config.my.tern;
  themeCfg = config.my.theme;

  configDir =
    if host.isDarwin then
      "${config.hm.home.homeDirectory}/Library/Application Support/Tern"
    else
      "${config.hm.xdg.configHome}/tern";

  themeFiles = [
    "orrery-dark.css"
    "orrery-light.css"
    "solforge-dark.css"
    "solforge-light.css"
  ];

  defaults = lib.importJSON ./defaults.json;
  overrides =
    lib.importJSON ./settings.json
    // {
      theme_dark = "${themeCfg.name}-dark";
      theme_light = "${themeCfg.name}-light";
    }
    // lib.optionalAttrs (cfg.package != null) (lib.importJSON ./managed-settings.json);
in
{
  options.my.tern = {
    enable = lib.mkEnableOption "Tern terminal package, configuration, and themes";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = if host.isDarwin then null else pkgs.nix-config-tern;
      defaultText = lib.literalExpression "if host.isDarwin then null else pkgs.nix-config-tern";
      description = ''
        Tern package to install. Defaults to null on macOS so Homebrew's
        stencil-tern cask installs /Applications/Tern.app with self-updates.
      '';
    };

    remote = {
      enable = lib.mkEnableOption "declarative Tern remote user service (UDP 8376 over Tailscale)" // {
        default = host.isNixos;
      };

      relay = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Relay URL passed to `tern remote serve --relay`, or null to pass
          `--relay none --no-stun --no-portmap` so remote sessions stay
          strictly direct over Tailscale and the router maps no public port.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        hm = {
          home = {
            packages = lib.optional (host.isNixos && cfg.package != null) cfg.package;

            file =
              lib.optionalAttrs host.isDarwin (
                builtins.listToAttrs (
                  map (file: {
                    name = "Library/Application Support/Tern/themes/${file}";
                    value.source = "${themeCfg.source}/tern/${file}";
                  }) themeFiles
                )
              )
              # Tern loads a symlinked package directory and reloads plugins
              # when the plugins directory changes.
              // lib.optionalAttrs config.my.ai.sandbox.enable {
                "${configDir}/plugins/temenos".source = ./temenos;
              };

            activation.ternSettings = mkMutableConfig {
              path = "${configDir}/settings.json";
              format = "json";
              inherit defaults overrides;
              pruneKeys = lib.optionals (cfg.package == null) [
                "auto_update"
                "desktop_integration"
              ];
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
        assertions = lib.optional (cfg.package == null) {
          assertion = config.my.darwin.homebrew.enable;
          message = "my.tern with package = null on macOS requires my.darwin.homebrew.enable = true.";
        };

        my.darwin.homebrew.casks = lib.optional (cfg.package == null) "stencil-tern";

        # Installing via systemPackages lets nix-darwin sync Tern.app into
        # /Applications/Nix Apps/Tern.app alongside /run/current-system/sw/bin/tern.
        environment.systemPackages = lib.optional (cfg.package != null) cfg.package;
      })
      (lib.optionalAttrs host.isNixos (
        lib.mkIf cfg.remote.enable {
          assertions = [
            {
              assertion = cfg.package != null;
              message = "my.tern.remote.enable requires my.tern.package to be non-null.";
            }
          ];

          # Allow Tern remote (Plane 2, e.g. Pixel 11 Pro) over Tailscale UDP 8376.
          networking.firewall.interfaces.tailscale0.allowedUDPPorts = [ 8376 ];

          # Keep the user service running across logout and before graphical login.
          users.users.${host.user}.linger = lib.mkDefault true;

          hm.systemd.user.services.tern-remote = {
            Unit = {
              Description = "Tern remote sessions (this user)";
              Documentation = "https://stencil.so";
              After = [ "network-online.target" ];
              StartLimitIntervalSec = 60;
              StartLimitBurst = 10;
            };
            Service = {
              Type = "exec";
              ExecStart = lib.concatStringsSep " " (
                [
                  (lib.getExe cfg.package)
                  "remote"
                  "serve"
                  "--user"
                  "--relay"
                  (if cfg.remote.relay == null then "none" else cfg.remote.relay)
                ]
                # Without a relay the tailnet is the only way in: skip public
                # address discovery and ask the router for no port mapping.
                ++ lib.optionals (cfg.remote.relay == null) [
                  "--no-stun"
                  "--no-portmap"
                ]
              );
              Restart = "on-failure";
              RestartSec = 2;
              RestartPreventExitStatus = 2;
              # Keep the session daemon and running shells alive across restarts.
              KillMode = "process";
              TimeoutStopSec = 10;
            };
            Install.WantedBy = [ "default.target" ];
          };
        }
      ))
    ]
  );
}
