{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai.memory;
  dreamCfg = cfg.dream;

  rumdlConfig = ./rumdl.toml;
  valeConfig = ./vale.ini;
  typosConfig = ../../../.typos.toml;
  dreamPrompt = ./dream-prompt.md;
  instructions = {
    memo = ./instructions.md;
    hy = ./instructions-hy.md;
  };

  pad2 = n: if n < 10 then "0${toString n}" else toString n;

  linterPath = lib.makeBinPath [
    pkgs.nix-config-vale
    pkgs.rumdl
    pkgs.typos
  ];

  wrappedMemo = pkgs.symlinkJoin {
    name = "memo-with-linters";
    paths = [ cfg.package ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram "$out/bin/memo" \
        --suffix PATH : ${lib.escapeShellArg linterPath} \
        --set-default MEMO_RUMDL_CONFIG ${lib.escapeShellArg "${rumdlConfig}"} \
        --set-default MEMO_VALE_CONFIG ${lib.escapeShellArg "${valeConfig}"} \
        --set-default MEMO_TYPOS_CONFIG ${lib.escapeShellArg "${typosConfig}"}
    '';
    meta.mainProgram = "memo";
  };

  wakeHookBin = pkgs.writeShellApplication {
    name = "nix-config-memory-wake";
    runtimeInputs = [ wrappedMemo ];
    text = ''
      export MEMORY_DIR=${lib.escapeShellArg cfg.dataDir}
      exec memo hook "$@"
    '';
  };

  harvestBin = pkgs.writeShellApplication {
    name = "nix-config-memory-harvest";
    runtimeInputs = [ wrappedMemo ];
    text = ''
      vault="''${MEMORY_DIR:-${lib.escapeShellArg cfg.dataDir}}"
      if [[ ! -f "$vault/index.md" ]]; then
        exit 0
      fi
      export MEMORY_DIR="$vault"
      exec memo harvest \
        --dir "$vault" \
        --host ${lib.escapeShellArg host.name} \
        --lookback ${lib.escapeShellArg dreamCfg.harvest.lookback} \
        "$@"
    '';
  };

  dreamBin = pkgs.writeShellApplication {
    name = "nix-config-memory-dream";
    runtimeInputs = [
      wrappedMemo
      pkgs.coreutils
      pkgs.jq
    ]
    ++ lib.optional (
      config.my.ai.omp.enable && config.my.ai.omp.package != null
    ) config.my.ai.omp.package;
    runtimeEnv = {
      DREAM_USER_PROFILE_BIN = "/etc/profiles/per-user/${host.user}/bin";
      DREAM_DATA_DIR = cfg.dataDir;
      DREAM_MAX_BYTES = toString dreamCfg.runner.maxBytes;
      DREAM_MAX_RETRIES = toString dreamCfg.runner.maxRetries;
      DREAM_MODEL = if dreamCfg.runner.model != null then dreamCfg.runner.model else "";
      DREAM_HARVEST = lib.boolToString dreamCfg.harvest.enable;
      DREAM_HOST_NAME = host.name;
      DREAM_HARVEST_LOOKBACK = dreamCfg.harvest.lookback;
      DREAM_PROMPT = "${dreamPrompt}";
    };
    text = builtins.readFile ./dream.sh;
  };

  obsidianSyncBin = pkgs.writeShellApplication {
    name = "nix-config-obsidian-sync";
    runtimeInputs = [
      cfg.obsidianSync.package
      pkgs.jq
    ];
    runtimeEnv.syncUnsupported = lib.boolToString (
      (config.my.ai.omp.enable && config.my.ai.local.parakeet.enable)
      || dreamCfg.harvest.enable
      || dreamCfg.runner.enable
    );
    text = ''
      vault=${lib.escapeShellArg cfg.dataDir}
      if [[ ! -d "$vault" ]] || ! status=$(ob sync-status --path "$vault" --json 2>/dev/null); then
        exit 0
      fi

      # JSON belongs to "unsupported". --file-types replaces the whole list.
      if [[ "$syncUnsupported" == true ]]; then
        types=$(jq -er '.fileTypes | if index("unsupported") then "" else . + ["unsupported"] | join(",") end' <<<"$status")
        if [[ -n "$types" ]]; then
          ob sync-config --path "$vault" --file-types "$types"
        fi
      fi
      exec ob sync --path "$vault" --continuous
    '';
  };
in
{
  options.my.ai.memory = {
    enable = lib.mkEnableOption "OKF v0.3 personal knowledge wiki (memo CLI, adaptive wake hooks, and headless Obsidian Sync)";

    package = lib.mkOption {
      type = lib.types.package;
      default = inputs.memory-wiki.packages.${host.system}.default;
      defaultText = lib.literalExpression "inputs.memory-wiki.packages.\${host.system}.default";
      description = "Compiled memo CLI package from the memory-wiki flake.";
    };

    tool = lib.mkOption {
      type = lib.types.enum [
        "memo"
        "hy"
      ];
      default = "memo";
      description = ''
        What agents are told to use as memory. `hy` comes from
        ~/src/hypomnema/scripts/install, not from this flake, and replaces memo's
        wake and recall in every harness. The memo CLI is there with either.
      '';
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.hm.home.homeDirectory}/wiki";
      defaultText = lib.literalExpression ''"''${config.hm.home.homeDirectory}/wiki"'';
      description = "Directory holding the OKF v0.3 Markdown vault (index.md, user.md, now.md, daily/, concepts).";
    };

    valeConfig = lib.mkOption {
      type = lib.types.path;
      default = valeConfig;
      internal = true;
      readOnly = true;
      description = "Default Vale configuration applied to curated wiki pages.";
    };

    dream = {
      harvest = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Periodically harvest local agy/omp/claude transcripts into immutable ~/wiki/spool/*.json batches. Only the nightly dream reads them.";
        };

        intervalSeconds = lib.mkOption {
          type = lib.types.int;
          default = 3600;
          description = "Interval in seconds between periodic local transcript harvests.";
        };

        lookback = lib.mkOption {
          type = lib.types.str;
          default = "24h";
          description = "Lookback window passed to `memo harvest --lookback` for untracked files on first sight.";
        };
      };

      runner = {
        enable = lib.mkEnableOption "nightly wiki dreaming synthesis on this host (enable on only one host in the fleet)";

        hour = lib.mkOption {
          type = lib.types.int;
          default = 3;
          description = "Local hour (0-23) to run the nightly dream synthesis.";
        };

        minute = lib.mkOption {
          type = lib.types.int;
          default = 15;
          description = "Local minute (0-59) to run the nightly dream synthesis.";
        };

        model = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Optional `omp --model` override for nightly dreaming (null uses omp's default model; set e.g. `local/glimmer-1.5` for local inference).";
        };

        maxBytes = lib.mkOption {
          type = lib.types.int;
          default = 180000;
          description = "Maximum rendered spool bytes handed to a single dreaming pass.";
        };

        maxRetries = lib.mkOption {
          type = lib.types.int;
          default = 3;
          description = "Maximum consecutive failed attempts before a spool batch is skipped until resolved.";
        };
      };
    };

    obsidianSync = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Install obsidian-headless (ob) and configure a per-user continuous
          Obsidian Sync daemon targeting dataDir. Activates automatically once
          `ob login` and `ob sync-setup` have been run on the host; disable the
          Obsidian desktop app's built-in Sync plugin for the same folder to
          avoid competing sync engines.
        '';
      };

      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.obsidian-headless;
        defaultText = lib.literalExpression "pkgs.obsidian-headless";
        description = "Obsidian Headless CLI package (ob).";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    my.ai.extraInstructions = builtins.readFile instructions.${cfg.tool};

    hm = lib.mkMerge [
      {
        home = {
          packages = [ wrappedMemo ] ++ lib.optional cfg.obsidianSync.enable cfg.obsidianSync.package;

          sessionVariables = {
            MEMORY_DIR = cfg.dataDir;
            MEMO_RUMDL_CONFIG = "${rumdlConfig}";
            MEMO_VALE_CONFIG = "${valeConfig}";
            MEMO_TYPOS_CONFIG = "${typosConfig}";
          };

          file =
            lib.optionalAttrs (cfg.tool == "memo") {
              ".local/bin/nix-config-memory-wake".source = lib.getExe wakeHookBin;
            }
            // lib.optionalAttrs dreamCfg.harvest.enable {
              ".local/bin/nix-config-memory-harvest".source = lib.getExe harvestBin;
            }
            // lib.optionalAttrs dreamCfg.runner.enable {
              ".local/bin/nix-config-memory-dream".source = lib.getExe dreamBin;
            };
        };
      }
      (lib.mkIf (cfg.obsidianSync.enable && host.isDarwin) {
        launchd.agents.obsidian-sync = {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe obsidianSyncBin) ];
            RunAtLoad = true;
            KeepAlive.SuccessfulExit = false;
            ThrottleInterval = 30;
            StandardOutPath = "${config.hm.xdg.stateHome}/obsidian-sync.log";
            StandardErrorPath = "${config.hm.xdg.stateHome}/obsidian-sync.log";
          };
        };
      })
      (lib.mkIf (dreamCfg.harvest.enable && host.isDarwin) {
        launchd.agents.memory-harvest = {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe harvestBin) ];
            StartInterval = dreamCfg.harvest.intervalSeconds;
            StandardOutPath = "${config.hm.xdg.stateHome}/memo-harvest.log";
            StandardErrorPath = "${config.hm.xdg.stateHome}/memo-harvest.log";
          };
        };
      })
      (lib.mkIf (dreamCfg.runner.enable && host.isDarwin) {
        launchd.agents.memory-dream = {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe dreamBin) ];
            StartCalendarInterval = [
              {
                Hour = dreamCfg.runner.hour;
                Minute = dreamCfg.runner.minute;
              }
            ];
            StandardOutPath = "${config.hm.xdg.stateHome}/memo-dream.log";
            StandardErrorPath = "${config.hm.xdg.stateHome}/memo-dream.log";
          };
        };
      })
      (lib.mkIf (cfg.obsidianSync.enable && host.isNixos) {
        systemd.user.services.obsidian-sync = {
          Unit = {
            Description = "Continuous headless Obsidian Sync for OKF memory vault";
            After = [ "network-online.target" ];
            ConditionPathExists = "${config.hm.xdg.configHome}/obsidian-headless/auth_token";
          };
          Service = {
            ExecStart = lib.getExe obsidianSyncBin;
            Restart = "on-failure";
            RestartSec = 30;
          };
          Install.WantedBy = [ "default.target" ];
        };
      })
      (lib.mkIf (dreamCfg.harvest.enable && host.isNixos) {
        systemd.user = {
          services.memory-harvest = {
            Unit.Description = "Harvest local agent transcripts into ~/wiki/spool";
            Service = {
              Type = "oneshot";
              ExecStart = lib.getExe harvestBin;
            };
          };
          timers.memory-harvest = {
            Unit.Description = "Periodic local agent transcript harvest";
            Timer = {
              OnBootSec = "15m";
              OnUnitActiveSec = "${toString dreamCfg.harvest.intervalSeconds}s";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };
      })
      (lib.mkIf (dreamCfg.runner.enable && host.isNixos) {
        systemd.user = {
          services.memory-dream = {
            Unit = {
              Description = "Nightly OKF wiki synthesis from harvested spool batches";
              After = [ "network-online.target" ];
            };
            Service = {
              Type = "oneshot";
              ExecStart = lib.getExe dreamBin;
            };
          };
          timers.memory-dream = {
            Unit.Description = "Nightly OKF wiki dream timer";
            Timer = {
              OnCalendar = "*-*-* ${pad2 dreamCfg.runner.hour}:${pad2 dreamCfg.runner.minute}:00";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };
      })
    ];
  };
}
