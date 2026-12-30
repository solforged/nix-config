{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai.hermes;
  packages = inputs.llm-agents.packages.${host.system};
  desktop = packages.hermes-desktop.override { hermes-agent = cfg.package; };
  hermesHome = "${host.home}/.hermes";
  hmLib = inputs.home-manager.lib.hm;
  mkMutableConfig = import ../../../lib/mkMutableConfig.nix { inherit hmLib lib pkgs; };
in
{
  options.my.ai.hermes = {
    enable = lib.mkEnableOption "Hermes Agent CLI";
    desktop.enable = lib.mkEnableOption "Hermes Desktop";
    gateway.enable = lib.mkEnableOption "local Hermes gateway at macOS login";

    package = lib.mkOption {
      type = lib.types.package;
      default = packages.hermes-agent;
      defaultText = lib.literalExpression "inputs.llm-agents.packages.\${host.system}.hermes-agent";
      description = "Hermes Agent package to install. Desktop requires the Numtide Hermes package interface.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = !cfg.gateway.enable || host.isDarwin;
            message = "my.ai.hermes.gateway.enable requires macOS.";
          }
        ];

        home-manager.users.${host.user}.home.packages = [ cfg.package ];
        # nix-darwin exposes the app bundle in /Applications/Nix Apps.
        environment.systemPackages = lib.optional cfg.desktop.enable desktop;
      }
      (lib.optionalAttrs host.isDarwin (
        lib.mkIf cfg.gateway.enable {
          launchd.user.agents.hermes-gateway = {
            path = [
              "/etc/profiles/per-user/${host.user}/bin"
              "/run/current-system/sw/bin"
              "${config.homebrew.prefix}/bin"
              "/usr/bin"
              "/bin"
              "/usr/sbin"
              "/sbin"
            ];
            environment = {
              HOME = host.home;
              HERMES_HOME = hermesHome;
              HERMES_SUPERVISED_CHILD = "1";
            };
            serviceConfig = {
              # Hermes uses this label to find and attach to the existing service.
              Label = "ai.hermes.gateway";
              ProgramArguments = [
                (lib.getExe cfg.package)
                "gateway"
                "run"
                "--external-supervisor"
              ];
              WorkingDirectory = host.home;
              LimitLoadToSessionType = "Aqua";
              RunAtLoad = true;
              KeepAlive.SuccessfulExit = false;
              ThrottleInterval = 30;
              ExitTimeOut = 60;
              Umask = 63; # 0077
            };
          };

          environment.etc."hermes/config.yaml".text = builtins.toJSON {
            webapp = {
              host = "127.0.0.1";
              public_url = "";
            };
            platforms = {
              api_server.enabled = false;
              webhook.enabled = false;
              msgraph_webhook.enabled = false;
            };
            approvals = {
              cron_mode = "deny";
              single_query_mode = "deny";
              unattended_mode = "deny";
            };
            security.redact_secrets = true;
            vault.onepassword.enabled = false;
          };

          home-manager.users.${host.user}.home.activation.hermesOnePassword =
            lib.mkIf config.my.onePassword.enable
              (mkMutableConfig {
                path = "${hermesHome}/config.yaml";
                format = "yaml";
                # Startup reads the raw profile config for secret sources. Leave
                # enablement and references alone until a provider is enrolled.
                overrides.secrets.onepassword = {
                  binary_path = "${config.homebrew.prefix}/bin/op";
                  cache_ttl_seconds = 0;
                };
              });
        }
      ))
    ]
  );
}
