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

  settings = {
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
      filesystem = {
        denyRead = secretFiles ++ secretDirs;
      }
      // lib.optionalAttrs (aiCfg.ovnfs.enable || aiCfg.memory.enable) {
        allowWrite =
          lib.optionals aiCfg.ovnfs.enable [
            "~/checkouts"
            "~/.local/state/ovnfs/git"
            "~/.local/state/ovnfs/bases"
          ]
          ++ lib.optional aiCfg.memory.enable aiCfg.memory.dataDir;
      };
    }
    // lib.optionalAttrs aiCfg.ovnfs.enable {
      excludedCommands = [ "ovnfs *" ];
    };
    hooks = {
      Stop = [
        {
          hooks = [
            {
              type = "command";
              command = "~/.local/bin/nix-config-diff-budget-stop --harness claude";
              timeout = 5;
            }
          ];
        }
      ];
    }
    // lib.optionalAttrs aiCfg.memory.enable {
      SessionStart = [
        {
          hooks = [
            {
              type = "command";
              command = "~/.local/bin/nix-config-memory-wake --harness claude";
              timeout = 10;
            }
          ];
        }
      ];
    }
    // lib.optionalAttrs aiCfg.vale.enable {
      # Opt-in per repo: silent unless the edited file's repo has a .vale.ini.
      PostToolUse = [
        {
          matcher = "Write|Edit|MultiEdit";
          hooks = [
            {
              type = "command";
              command = "~/.local/bin/nix-config-vale-post-edit";
              timeout = 20;
            }
          ];
        }
      ];
    }
    // lib.optionalAttrs aiCfg.ovnfs.enable {
      WorktreeCreate = [
        {
          hooks = [
            {
              type = "command";
              command = "~/.local/bin/nix-config-ovnfs-worktree-create";
              timeout = 60;
            }
          ];
        }
      ];
      WorktreeRemove = [
        {
          hooks = [
            {
              type = "command";
              command = "~/.local/bin/nix-config-ovnfs-worktree-remove";
              timeout = 60;
            }
          ];
        }
      ];
    };
  };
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
    home-manager.users.${host.user}.home = {
      packages = lib.optional (cfg.package != null) cfg.package;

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
        mode = "600";
      };
    };
  };
}
