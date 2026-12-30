{
  config,
  host,
  lib,
  mkMutableConfig,
  ...
}:
let
  aiCfg = config.my.ai;
  cfg = aiCfg.claudeCode;

  # Credentials kept out of Claude's Read tool and sandboxed Bash.
  inherit (import ../sandbox/policy.nix { inherit host lib; }) secretFiles secretDirs;

  hook = command: timeout: {
    hooks = [
      {
        type = "command";
        inherit command timeout;
      }
    ];
  };

  baseSettings = {
    attribution = {
      commit = "";
      pr = "";
    };
    autoMemoryEnabled = false;
    skipDangerousModePermissionPrompt = true;
    theme = "auto";
    worktree.baseRef = "head";
    statusLine = {
      type = "command";
      command = "~/.local/bin/nix-config-agent-statusline --harness claude";
      refreshInterval = 10;
    };
    permissions = {
      defaultMode = "bypassPermissions";
      deny = map (p: "Read(${p})") secretFiles ++ map (p: "Read(${p}/**)") secretDirs;
    };
    sandbox = {
      enabled = true;
      autoAllowBashIfSandboxed = true;
      filesystem = {
        allowWrite = [
          "~/.cache/uv"
        ]
        ++ lib.optionals aiCfg.ovnfs.enable [
          "~/checkouts"
          "~/.local/state/ovnfs/git"
          "~/.local/state/ovnfs/bases"
        ]
        ++ lib.optional aiCfg.memory.enable aiCfg.memory.dataDir;
        denyRead = secretFiles ++ secretDirs;
      };
    };
    hooks.Stop = [ (hook "~/.local/bin/nix-config-diff-budget-stop --harness claude" 5) ];
  }
  // lib.optionalAttrs host.isDarwin {
    env.SSL_CERT_FILE = "/etc/ssl/cert.pem";
  };

  # Keys that exist only while their feature is on. Overrides replace lists
  # outright, so Nix already owns them; once a feature is off its keys are
  # pruned instead of left pointing at hook binaries the switch removed.
  featureSettings = [
    {
      enable = aiCfg.ovnfs.enable;
      path = [
        "sandbox"
        "excludedCommands"
      ];
      value = [
        "fleet-ovnfs-new *"
        "ovnfs ls *"
        "ovnfs status *"
        "ovnfs start *"
        "ovnfs diff *"
        "ovnfs apply *"
        "ovnfs land *"
        "ovnfs pull *"
        "ovnfs rm *"
      ];
    }
    {
      enable = aiCfg.memory.enable;
      path = [
        "hooks"
        "SessionStart"
      ];
      value = [
        (hook (
          if aiCfg.memory.tool == "hy" then
            "~/.local/bin/hy rules --harness claude"
          else
            "~/.local/bin/nix-config-memory-wake --harness claude"
        ) 10)
      ];
    }
    {
      enable = aiCfg.memory.enable && aiCfg.memory.tool == "memo";
      path = [
        "hooks"
        "UserPromptSubmit"
      ];
      value = [ (hook "~/.local/bin/nix-config-memory-wake --event prompt --harness claude" 5) ];
    }
    {
      # Opt-in per repo: silent unless the edited file's repo has a .vale.ini.
      enable = aiCfg.vale.enable;
      path = [
        "hooks"
        "PostToolUse"
      ];
      value = [
        (hook "~/.local/bin/nix-config-vale-post-edit" 20 // { matcher = "Write|Edit|MultiEdit"; })
      ];
    }
  ];

  enabledFeatures = lib.filter (feature: feature.enable) featureSettings;
  disabledFeatures = lib.filter (feature: !feature.enable) featureSettings;

  settings = lib.foldl' (
    acc: feature: lib.recursiveUpdate acc (lib.setAttrByPath feature.path feature.value)
  ) baseSettings enabledFeatures;
in
{
  options.my.ai.claudeCode = {
    enable = lib.mkEnableOption "Claude Code guardrails, instructions, skills, and hooks (passive by default)";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = ''
        Claude Code package to install. Defaults to null so guardrails stay
        active passively for on-demand `nix run llm-agents#claude-code` runs.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    hm = {
      # Home Manager's module installs the package and ships the shared MCP
      # servers as a personal plugin, which leaves ~/.claude.json alone.
      programs.claude-code = {
        enable = true;
        inherit (cfg) package;
        inherit (aiCfg) mcpServers;
        configDir = "${config.hm.home.homeDirectory}/.claude";
      };

      home = {
        file =
          lib.mapAttrs' (
            name: source:
            lib.nameValuePair ".claude/skills/${name}" {
              inherit source;
              recursive = true;
            }
          ) aiCfg.skills
          // lib.optionalAttrs (aiCfg.renderedInstructions != null) {
            ".claude/CLAUDE.md".source = aiCfg.renderedInstructions;
          };

        activation.claudeCodeSettings = mkMutableConfig {
          path = "${config.hm.home.homeDirectory}/.claude/settings.json";
          format = "json";
          overrides = settings;
          pruneKeys = map (feature: feature.path) disabledFeatures ++ [
            [
              "hooks"
              "WorktreeCreate"
            ]
            [
              "hooks"
              "WorktreeRemove"
            ]
          ];
          mode = "600";
        };
      };
    };
  };
}
