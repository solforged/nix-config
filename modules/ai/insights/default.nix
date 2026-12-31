{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  aiCfg = config.my.ai;
  cfg = aiCfg.insights;
  ompCfg = aiCfg.omp;

  pad2 = n: if n < 10 then "0${toString n}" else toString n;

  runtimeSrc = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./cli.mjs
      ./extract.mjs
      ./facet-schema.json
      ./lessons.mjs
      ./parse.mjs
      ./stats.mjs
    ];
  };

  ompPkg = if ompCfg.enable && ompCfg.package != null then ompCfg.package else null;
  ompBin = if ompPkg != null then lib.getExe ompPkg else "omp";

  insightsBin = pkgs.writeShellApplication {
    name = "nix-config-insights";
    runtimeInputs = [ pkgs.nodejs ] ++ lib.optional (ompPkg != null) ompPkg;
    text = ''
      export INSIGHTS_DEFAULT_MODEL=''${INSIGHTS_DEFAULT_MODEL:-${lib.escapeShellArg cfg.model}}
      export INSIGHTS_LESSONS_MODEL=''${INSIGHTS_LESSONS_MODEL:-${lib.escapeShellArg cfg.lessons.model}}
      export INSIGHTS_DEFAULT_DAYS=''${INSIGHTS_DEFAULT_DAYS:-${toString cfg.days}}
      export INSIGHTS_DEFAULT_CONCURRENCY=''${INSIGHTS_DEFAULT_CONCURRENCY:-${toString cfg.concurrency}}
      export INSIGHTS_SCHEMA_PATH=${lib.escapeShellArg "${runtimeSrc}/facet-schema.json"}
      export INSIGHTS_OMP_BIN=''${INSIGHTS_OMP_BIN:-${lib.escapeShellArg ompBin}}
      exec node ${lib.escapeShellArg "${runtimeSrc}/cli.mjs"} "$@"
    '';
  };

  extractTimerBin = pkgs.writeShellApplication {
    name = "nix-config-insights-extract";
    runtimeInputs = [
      insightsBin
      pkgs.coreutils
      pkgs.flock
    ];
    text = ''
      export PATH="$PATH:/etc/profiles/per-user/${host.user}/bin"

      state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/insights"
      (umask 077 && mkdir -p "$state_dir")

      # The kernel drops the lock when the run exits, crashes included.
      exec 9>"$state_dir/extract.flock"
      if ! flock -n 9; then
        echo "ai-insights: another extraction run is already active" >&2
        exit 0
      fi

      status=0
      nix-config-insights extract \
        --skip-active \
        --days ${toString cfg.days} \
        --max-new ${toString cfg.maxNewPerRun} || status=$?
    ''
    + lib.optionalString cfg.lessons.enable ''
      # Still runs after a failed extraction, so unused lessons get archived.
      timeout 45m nix-config-insights lessons run || status=$?
    ''
    + ''
      exit "$status"
    '';
  };

  promptBody = builtins.readFile ./prompt.md;

  ompCommandFile = pkgs.writeText "insights.md" (
    ''
      ---
      description: Analyze recent sessions for friction, command usage, and reusable prompts or rules
      argument-hint: "[days or focus]"
      ---

    ''
    + promptBody
    + ''

      ## Arguments (if supplied)

      $ARGUMENTS
    ''
  );

  sharedSkillFile = pkgs.writeText "SKILL.md" (
    ''
      ---
      name: insights
      description: "Analyzes recent Antigravity, Claude Code, and omp sessions for workflow friction, draft usage, and reusable prompt templates, rules, or skills."
      disable-model-invocation: true
      argument-hint: "[days or focus]"
      ---

    ''
    + promptBody
  );

  sharedSkillDir = pkgs.linkFarm "insights-skill" [
    {
      name = "SKILL.md";
      path = sharedSkillFile;
    }
  ];
in
{
  options.my.ai.insights = {
    enable = lib.mkEnableOption "nightly session facet caching and cross-harness /insights workflow";

    model = lib.mkOption {
      type = lib.types.str;
      default = "tiny";
      description = "omp --model role or model ID used for per-session facet extraction (e.g. tiny, judge, smol, or a local model).";
    };

    days = lib.mkOption {
      type = lib.types.int;
      default = 14;
      description = "Default lookback window in days for facet extraction and /insights synthesis.";
    };

    concurrency = lib.mkOption {
      type = lib.types.int;
      default = 4;
      description = "Maximum parallel omp facet extraction processes.";
    };

    maxNewPerRun = lib.mkOption {
      type = lib.types.int;
      default = 40;
      description = "Maximum uncached sessions extracted per scheduled nightly run.";
    };

    lessons = {
      enable = lib.mkEnableOption "nightly trial rules and skills written from this host's sessions, and archived when unused or not working";

      model = lib.mkOption {
        type = lib.types.str;
        default = "default";
        description = "omp --model role or model ID that writes trial lessons. Loading checks use the extraction model.";
      };
    };

    schedule = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Run nightly background facet extraction on this host via launchd or systemd.";
      };

      hour = lib.mkOption {
        type = lib.types.int;
        default = 3;
        description = "Local hour (0-23) to run nightly facet extraction.";
      };

      minute = lib.mkOption {
        type = lib.types.int;
        default = 35;
        description = "Local minute (0-59) to run nightly facet extraction.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    my.ai.skills.insights = sharedSkillDir;

    hm = lib.mkMerge [
      {
        home = {
          packages = [ insightsBin ];

          file = {
            ".local/bin/nix-config-insights".source = lib.getExe insightsBin;
          }
          // lib.optionalAttrs cfg.schedule.enable {
            ".local/bin/nix-config-insights-extract".source = lib.getExe extractTimerBin;
          }
          // lib.optionalAttrs ompCfg.enable {
            ".omp/agent/commands/insights.md".source = ompCommandFile;
          };
        };
      }
      (lib.mkIf (cfg.schedule.enable && host.isDarwin) {
        launchd.agents.ai-insights = {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe extractTimerBin) ];
            StartCalendarInterval = [
              {
                Hour = cfg.schedule.hour;
                Minute = cfg.schedule.minute;
              }
            ];
            StandardOutPath = "${config.hm.xdg.stateHome}/ai-insights.log";
            StandardErrorPath = "${config.hm.xdg.stateHome}/ai-insights.log";
          };
        };
      })
      (lib.mkIf (cfg.schedule.enable && host.isNixos) {
        systemd.user = {
          services.ai-insights = {
            Unit = {
              Description = "Nightly session facet extraction for /insights";
              After = [ "network-online.target" ];
            };
            Service = {
              Type = "oneshot";
              ExecStart = lib.getExe extractTimerBin;
            };
          };
          timers.ai-insights = {
            Unit.Description = "Nightly session facet extraction timer";
            Timer = {
              OnCalendar = "*-*-* ${pad2 cfg.schedule.hour}:${pad2 cfg.schedule.minute}:00";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };
      })
    ];
  };
}
