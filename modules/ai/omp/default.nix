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

  skillLinks = lib.mapAttrs' (
    name: source:
    lib.nameValuePair "${agentDir}/skills/${name}" {
      inherit source;
      recursive = true;
    }
  ) skills;

  # Link files individually so locally authored commands and rules can coexist.
  fileLinks =
    subdir: dir: suffix:
    let
      files = lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix suffix name) (
        builtins.readDir dir
      );
    in
    lib.mapAttrs' (
      name: _: lib.nameValuePair "${agentDir}/${subdir}/${name}" { source = dir + "/${name}"; }
    ) files;

  extensionFiles = [
    "nous-portal.ts"
    "pty-pager-guard.ts"
    "x-read.ts"
  ]
  ++ lib.optional aiCfg.local.glimmer.enable "glimmer-provider.mts"
  ++ lib.optional aiCfg.local.glimmer.enable "llama-glimmer.ts"
  ++ lib.optional (aiCfg.insights.enable && aiCfg.insights.lessons.enable) "lessons.ts"
  ++ lib.optional aiCfg.memory.enable "nota.ts"
  ++ lib.optional aiCfg.sandbox.enable "temenos.ts";

  # Interpolate the source so the file keeps path context: a `+` path drops
  # context and home-manager flattens each file into a lone store output,
  # leaving `./glimmer-provider.mts` with no sibling to import.
  extensionLinks = builtins.listToAttrs (
    map (file: {
      name = "${agentDir}/extensions/${file}";
      value.source = "${./.}/extensions/${file}";
    }) extensionFiles
  );

  settings = import ./settings.nix {
    inherit lib;
    inherit (aiCfg) local;
  };
  mergeConfig =
    ext:
    (mkMutableConfig (
      settings
      // {
        path = "${configBase}.${ext}";
        format = "yaml";
      }
    )).data;
in
{
  options.my.ai.omp = {
    enable = lib.mkEnableOption "Oh My Pi (omp) profile, extensions, rules, commands, themes, and skills";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = inputs.omp.packages.${host.system}.omp;
      defaultText = lib.literalExpression "inputs.omp.packages.\${host.system}.omp";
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
    # Sessions that are already running keep their colors.
    my.theme.onApply = lib.mkIf (cfg.package != null) ''
      if [ "$(${lib.getExe cfg.package} config get theme.dark)" != "$family-dark" ]; then
        try ${lib.getExe cfg.package} config set theme.dark "$family-dark"
        try ${lib.getExe cfg.package} config set theme.light "$family-light"
      fi
    '';

    hm.home = {
      packages = lib.optional (cfg.command != null) cfg.command;

      file = lib.mkMerge [
        skillLinks
        extensionLinks
        (fileLinks "themes" "${themeCfg.source}/omp" ".json")
        (fileLinks "commands" ./commands ".md")
        (fileLinks "rules" ./rules ".md")

        (lib.mkIf aiCfg.local.parakeet.enable {
          "${agentDir}/extensions/dictation.ts".source = "${./.}/extensions/dictation.ts";
          "${agentDir}/dictation/draft.mjs".source = ./dictation/draft.mjs;
          "${agentDir}/extensions/parakeet.ts".source = "${../local}/parakeet.ts";
          "${agentDir}/extensions/cache.mjs".source = ../local/cache.mjs;
        })
        { "${agentDir}/AGENTS.md".source = aiCfg.instructions; }
      ];

      activation = {
        # Apply seeded defaults, local edits, then authoritative presets and overrides.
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
