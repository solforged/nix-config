{
  config,
  hmLib,
  host,
  inputs,
  lib,
  mkMutableConfig,
  ...
}:
let
  aiCfg = config.my.ai;
  cfg = aiCfg.omp;
  themeCfg = config.my.theme;

  agentDir = ".omp/agent";
  configBase = "${config.hm.home.homeDirectory}/${agentDir}/config";

  # omp writes commit messages itself through its commit model role, and gets
  # /insights as a slash command in commands/insights.md.
  skills = removeAttrs aiCfg.skills [
    "commit"
    "insights"
  ];

  markdownFiles =
    dir:
    lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".md" name) (builtins.readDir dir);

  commandFiles = markdownFiles ./commands;
  ruleFiles = markdownFiles ./rules;

  extensionFiles = [
    "nous-portal.ts"
    "pty-pager-guard.ts"
  ]
  ++ lib.optional aiCfg.local.glimmer.enable "muse-glimmer.ts"
  ++ lib.optional aiCfg.local.glimmerGguf.enable "llama-glimmer.ts"
  ++ lib.optional (aiCfg.memory.enable && aiCfg.memory.tool == "memo") "memory-wake.ts"
  ++ lib.optional aiCfg.sandbox.enable "temenos.ts";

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
      # Remove the old seeded preset too: it would shadow the global role.
      pruneKeys = [
        "modelPresets.default.modelRoles.dictation"
        "modelRoles.dictation"
        "retry.fallbackChains.dictation"
        "retry.fallbackChains.muse-inference/glimmer_1_5"
      ];
      overridesFiles = lib.optional aiCfg.local.parakeet.enable ../local/speech.yml;
      overrides = {
        # Only the session's cache check can turn the microphone on.
        stt.enabled = false;
        retry.fallbackChains =
          lib.optionalAttrs aiCfg.local.glimmer.enable {
            "muse-inference/glimmer_1_5" = [ ];
          }
          // lib.optionalAttrs aiCfg.local.glimmerGguf.enable {
            "llama-glimmer/glimmer_1_5_uncensored" = [ ];
          };
      };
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

    command = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      internal = true;
      default = cfg.package;
      description = "Package providing the `omp` command on PATH; modules that need omp itself use `package`.";
    };
  };

  config = lib.mkIf cfg.enable {
    hm.home = {
      packages = lib.optional (cfg.command != null) cfg.command;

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
        // lib.mapAttrs' (
          name: _type:
          lib.nameValuePair "${agentDir}/rules/${name}" {
            source = ./rules + "/${name}";
          }
        ) ruleFiles
        // lib.mapAttrs' (
          name: _type:
          lib.nameValuePair "${agentDir}/commands/${name}" {
            source = ./commands + "/${name}";
          }
        ) commandFiles
        // lib.optionalAttrs aiCfg.local.parakeet.enable {
          "${agentDir}/extensions/dictation.ts".source = "${./.}/extensions/dictation.ts";
          "${agentDir}/dictation/draft.mjs".source = ./dictation/draft.mjs;
          "${agentDir}/extensions/parakeet.ts".source = "${../local}/parakeet.ts";
          "${agentDir}/extensions/cache.mjs".source = ../local/cache.mjs;
        }
        // lib.optionalAttrs (aiCfg.renderedInstructions != null) {
          "${agentDir}/AGENTS.md".source = aiCfg.renderedInstructions;
        };

      activation = {
        # Preserve /model and preset edits outside the managed local roles.
        ompConfig = hmLib.dag.entryAfter [ "linkGeneration" ] ''
          if [[ ! -e ${lib.escapeShellArg configBase}.yml && -e ${lib.escapeShellArg configBase}.yaml ]]; then
            ${mergeConfig "yaml"}
          else
            ${mergeConfig "yml"}
          fi
        '';

        ompVocabulary = lib.mkIf aiCfg.local.parakeet.enable (
          hmLib.dag.entryAfter [ "linkGeneration" ] ''
            legacy="$HOME/${agentDir}/dictation.json"
            vocabulary=${lib.escapeShellArg aiCfg.memory.dataDir}/vocabulary
            if [[ -f "$legacy" ]]; then
              if [[ -e "$vocabulary/dictation.json" ]]; then
                echo "Both dictionaries exist. Merge $legacy into $vocabulary/dictation.json manually." >&2
              else
                run mkdir -p -m 700 "$vocabulary"
                run mv -n "$legacy" "$vocabulary/dictation.json"
              fi
            fi
          ''
        );

        ompMcp = lib.mkIf (aiCfg.mcpServers != { }) (mkMutableConfig {
          path = "${config.hm.home.homeDirectory}/${agentDir}/mcp.json";
          format = "json";
          overrides.mcpServers = aiCfg.mcpServers;
          mode = "600";
        });
      };
    };
  };
}
