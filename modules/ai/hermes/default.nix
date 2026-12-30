{
  config,
  host,
  inputs,
  lib,
  mkMutableConfig,
  pkgs,
  ...
}:
let
  cfg = config.my.ai.hermes;
  packages = inputs.llm-agents.packages.${host.system};
  desktopRaw = packages.hermes-desktop.override { hermes-agent = cfg.package; };

  # Electron does not infer gnome-libsecret under standalone Hyprland sessions;
  # symlinkJoin wraps the launcher without rebuilding hermes-desktop from source.
  desktop =
    if host.isNixos then
      pkgs.symlinkJoin {
        name = "hermes-desktop";
        paths = [ desktopRaw ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postBuild = ''
          wrapProgram "$out/bin/hermes-desktop" \
            --add-flags "--password-store=gnome-libsecret"
        '';
      }
    else
      desktopRaw;

  hermesHome = "${host.home}/.hermes";
  opPath =
    if host.isDarwin then "${config.homebrew.prefix}/bin/op" else "/run/current-system/sw/bin/op";
in
{
  imports = [ ./gateway.nix ];

  options.my.ai.hermes = {
    enable = lib.mkEnableOption "Hermes Agent CLI";
    desktop.enable = lib.mkEnableOption "Hermes Desktop";
    nota.enable = lib.mkEnableOption "Nota as Hermes's only memory, replacing its built-in MEMORY.md and USER.md";

    extras = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "mcp"
        "exa"
        "firecrawl"
        "parallel-web"
        "ddgs"
      ];
      description = "Optional Python extras passed to Numtide's hermes-agent package.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = packages.hermes-agent.override { inherit (cfg) extras; };
      defaultText = lib.literalExpression "inputs.llm-agents.packages.\${host.system}.hermes-agent.override { inherit (cfg) extras; }";
      description = "Hermes Agent package to install. Desktop requires the Numtide Hermes package interface.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.nota.enable -> config.my.ai.memory.enable;
        message = "my.ai.hermes.nota.enable requires my.ai.memory.enable = true.";
      }
    ];

    # nix-darwin exposes Hermes.app in /Applications/Nix Apps; NixOS installs
    # hermes-desktop, its desktop entry, and hicolor icons into the system profile.
    environment.systemPackages = lib.optional cfg.desktop.enable desktop;

    hm.home = {
      packages = [ cfg.package ];

      # From the same input as the nota CLI, so the plugin and its commands match.
      file.".hermes/plugins/nota" = lib.mkIf cfg.nota.enable {
        source = "${inputs.nota}/hermes";
      };

      activation.hermesConfig =
        lib.mkIf (config.my.onePassword.enable || cfg.nota.enable)
          (mkMutableConfig {
            path = "${hermesHome}/config.yaml";
            format = "yaml";
            overrides =
              # Startup reads the raw profile config for secret sources. Leave
              # enablement and references alone until a provider is enrolled.
              lib.optionalAttrs config.my.onePassword.enable {
                security.redact_secrets = true;
                vault.onepassword.enabled = false;
                secrets.onepassword = {
                  binary_path = opPath;
                  cache_ttl_seconds = 0;
                };
              }
              // lib.optionalAttrs cfg.nota.enable {
                memory = {
                  memory_enabled = false;
                  user_profile_enabled = false;
                  provider = "nota";
                };
              };
            # Turning nota off gives Hermes its built-in memory back.
            pruneKeys = lib.optionals (!cfg.nota.enable) [
              "memory.memory_enabled"
              "memory.user_profile_enabled"
              "memory.provider"
            ];
          });
    };
  };
}
