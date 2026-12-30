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
  cfg = aiCfg.claudeCode;
  hmCfg = config.home-manager.users.${host.user};
  hmLib = inputs.home-manager.lib.hm;
  mkMutableConfig = import ../../../lib/mkMutableConfig.nix { inherit hmLib lib pkgs; };

  # Credentials kept out of Claude's Read tool and sandboxed Bash.
  secretFiles = [
    "~/.config/git/github-readonly-token"
    "~/.ssh/id_*"
  ];

  secretDirs = [
    "~/.config/age"
    "~/.config/fnox"
    "~/.config/gh"
    "~/.config/git/guard"
  ]
  ++ lib.optionals host.isDarwin [
    "~/.obsidian-headless"
    "~/Library/Application Support/BraveSoftware"
    "~/Library/Application Support/Chromium"
    "~/Library/Application Support/Google/Chrome"
    "~/Library/Application Support/Signal"
    "~/Library/Group Containers/2BUA8C4S2C.com.1password"
  ]
  ++ lib.optionals host.isNixos [
    "~/.config/1Password"
    "~/.config/BraveSoftware"
    "~/.config/Signal"
    "~/.config/chromium"
    "~/.config/google-chrome"
    "~/.config/obsidian-headless"
    "~/.gnupg"
    "~/.local/share/gnupg"
    "~/.local/share/keyrings"
  ];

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
    worktree.baseRef = "fresh";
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
      filesystem.denyRead = secretFiles ++ secretDirs;
    };
    hooks.Stop = [ (hook "~/.local/bin/nix-config-diff-budget-stop --harness claude" 5) ];
  };

  # Keys that exist only while their feature is on. Overrides replace lists
  # outright, so Nix already owns them; once a feature is off its keys are
  # pruned instead of left pointing at hook binaries the switch removed.
  featureSettings = [
    {
      enable = aiCfg.ovnfs.enable || aiCfg.memory.enable;
      path = [
        "sandbox"
        "filesystem"
        "allowWrite"
      ];
      value =
        lib.optionals aiCfg.ovnfs.enable [
          "~/checkouts"
          "~/.local/state/ovnfs/git"
          "~/.local/state/ovnfs/bases"
        ]
        ++ lib.optional aiCfg.memory.enable aiCfg.memory.dataDir;
    }
    {
      enable = aiCfg.ovnfs.enable;
      path = [
        "sandbox"
        "excludedCommands"
      ];
      value = [ "ovnfs *" ];
    }
    {
      enable = aiCfg.memory.enable;
      path = [
        "hooks"
        "SessionStart"
      ];
      value = [ (hook "~/.local/bin/nix-config-memory-wake --harness claude" 10) ];
    }
    {
      enable = aiCfg.memory.enable;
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
    {
      enable = aiCfg.ovnfs.enable;
      path = [
        "hooks"
        "WorktreeCreate"
      ];
      value = [ (hook "~/.local/bin/nix-config-ovnfs-worktree-create" 60) ];
    }
    {
      enable = aiCfg.ovnfs.enable;
      path = [
        "hooks"
        "WorktreeRemove"
      ];
      value = [ (hook "~/.local/bin/nix-config-ovnfs-worktree-remove" 60) ];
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
    home-manager.users.${host.user} = {
      # Home Manager's module installs the package and ships the shared MCP
      # servers as a personal plugin, which leaves ~/.claude.json alone.
      programs.claude-code = {
        enable = true;
        inherit (cfg) package;
        inherit (aiCfg) mcpServers;
        configDir = "${hmCfg.home.homeDirectory}/.claude";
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
          path = "${hmCfg.home.homeDirectory}/.claude/settings.json";
          format = "json";
          overrides = settings;
          pruneKeys = map (feature: feature.path) disabledFeatures;
          mode = "600";
        };
      };
    };
  };
}
