{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  aiCfg = config.my.ai;
  cfg = aiCfg.omp;
  themeCfg = config.my.theme;
  hmCfg = config.home-manager.users.${host.user};
  hmLib = inputs.home-manager.lib.hm;
  mkMutableConfig = import ../../../lib/mkMutableConfig.nix { inherit hmLib lib pkgs; };

  agentDir = ".omp/agent";
  configBase = "${hmCfg.home.homeDirectory}/${agentDir}/config";

  # omp writes commit messages itself through its commit model role.
  skills = removeAttrs aiCfg.skills [ "commit" ];

  extensionFiles = [
    "muse-glimmer.ts"
    "nous-portal.ts"
    "pty-pager-guard.ts"
  ]
  ++ lib.optional aiCfg.memory.enable "memory-wake.ts";

  themeDir = "${themeCfg.source}/omp";
  themeFiles = lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".json" name) (
    builtins.readDir themeDir
  );

  mergeConfig =
    ext:
    (mkMutableConfig {
      path = "${configBase}.${ext}";
      format = "yaml";
      defaultsFiles = [
        ./defaults.yml
        ./presets.yml
      ];
      mode = "600";
    }).data;
in
{
  options.my.ai.omp = {
    enable = lib.mkEnableOption "Oh My Pi (omp) profile, extensions, rules, commands, themes, and skills";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = inputs.llm-agents.packages.${host.system}.omp;
      defaultText = lib.literalExpression "inputs.llm-agents.packages.\${host.system}.omp";
      description = "omp package to install, or null to use an externally managed omp.";
    };
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${host.user}.home = {
      packages = lib.optional (cfg.package != null) cfg.package;

      file =
        lib.mapAttrs' (
          name: source:
          lib.nameValuePair "${agentDir}/skills/${name}" {
            inherit source;
            recursive = true;
          }
        ) skills
        // builtins.listToAttrs (
          map (file: {
            name = "${agentDir}/extensions/${file}";
            value.source = ./extensions + "/${file}";
          }) extensionFiles
        )
        // lib.mapAttrs' (
          name: _type:
          lib.nameValuePair "${agentDir}/themes/${name}" {
            source = "${themeDir}/${name}";
          }
        ) themeFiles
        // {
          "${agentDir}/rules/python-inline-quote-escape.md".source = ./rules/python-inline-quote-escape.md;
          "${agentDir}/commands/grill-me.md".source = ./commands/grill-me.md;
        }
        // lib.optionalAttrs (aiCfg.renderedInstructions != null) {
          "${agentDir}/AGENTS.md".source = aiCfg.renderedInstructions;
        };

      activation = {
        # Seed defaults.yml and presets.yml as missing-only so local /model and
        # preset edits persist across switches.
        ompConfig = hmLib.dag.entryAfter [ "linkGeneration" ] ''
          if [[ ! -e ${lib.escapeShellArg configBase}.yml && -e ${lib.escapeShellArg configBase}.yaml ]]; then
            ${mergeConfig "yaml"}
          else
            ${mergeConfig "yml"}
          fi
        '';

        ompMcp = lib.mkIf (aiCfg.mcpServers != { }) (mkMutableConfig {
          path = "${hmCfg.home.homeDirectory}/${agentDir}/mcp.json";
          format = "json";
          overrides.mcpServers = aiCfg.mcpServers;
          mode = "600";
        });
      };
    };
  };
}
