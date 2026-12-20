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
  hmCfg = config.home-manager.users.${host.user};

  rumdlConfig = ./rumdl.toml;
  valeConfig = ./vale.ini;
  typosConfig = ../../../.typos.toml;
  dreamPrompt = ./dream-prompt.md;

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
    text = ''
      export PATH="$PATH:/etc/profiles/per-user/${host.user}/bin"
      vault="''${MEMORY_DIR:-${lib.escapeShellArg cfg.dataDir}}"
      state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/memory-wiki"
      retry_file="$state_dir/dream-retries.json"
      lock_dir="''${TMPDIR:-/tmp}/nix-config-memory-dream.lock"
      max_bytes=${toString dreamCfg.runner.maxBytes}
      max_retries=${toString dreamCfg.runner.maxRetries}
      model=${lib.escapeShellArg (if dreamCfg.runner.model != null then dreamCfg.runner.model else "")}
      dry_run=false
      run_harvest=${lib.boolToString dreamCfg.harvest.enable}

      while [[ $# -gt 0 ]]; do
        case "$1" in
          --dry-run)
            dry_run=true
            shift
            ;;
          --no-harvest)
            run_harvest=false
            shift
            ;;
          --model)
            model="$2"
            shift 2
            ;;
          *)
            echo "usage: nix-config-memory-dream [--dry-run] [--no-harvest] [--model <model>]" >&2
            exit 2
            ;;
        esac
      done

      if [[ ! -f "$vault/index.md" ]]; then
        exit 0
      fi
      export MEMORY_DIR="$vault"
      mkdir -p "$state_dir"

      acquire_lock() {
        if mkdir "$lock_dir" 2>/dev/null; then
          printf '%s\n' "$$" > "$lock_dir/pid"
          return 0
        fi
        if [[ -f "$lock_dir/pid" ]]; then
          old_pid=$(cat "$lock_dir/pid" 2>/dev/null || true)
          if [[ -n "$old_pid" ]] && ! kill -0 "$old_pid" 2>/dev/null; then
            rm -rf "$lock_dir"
            if mkdir "$lock_dir" 2>/dev/null; then
              printf '%s\n' "$$" > "$lock_dir/pid"
              return 0
            fi
          fi
        fi
        echo "memory-dream: another run is already active" >&2
        return 1
      }

      acquire_lock || exit 0
      tmp_dir=$(mktemp -d)
      cleanup() {
        rm -rf "$tmp_dir" "$lock_dir"
      }
      trap cleanup EXIT

      if [[ "$run_harvest" == true && "$dry_run" == false ]]; then
        memo harvest \
          --dir "$vault" \
          --host ${lib.escapeShellArg host.name} \
          --lookback ${lib.escapeShellArg dreamCfg.harvest.lookback}
      fi

      if [[ ! -f "$retry_file" ]]; then
        printf '{}\n' > "$retry_file"
      fi

      update_retries() {
        local action="$1"
        local manifest="$2"
        local next_json="$tmp_dir/retries.json"
        if [[ "$action" == "clear" ]]; then
          jq --rawfile m "$manifest" '
            ($m | split("\n") | map(select(length > 0))) as $keys
            | reduce $keys[] as $k (.; del(.[$k]))
          ' "$retry_file" > "$next_json"
        else
          jq --rawfile m "$manifest" '
            ($m | split("\n") | map(select(length > 0))) as $keys
            | reduce $keys[] as $k (.; .[$k] = ((.[$k] // 0) + 1))
          ' "$retry_file" > "$next_json"
        fi
        mv "$next_json" "$retry_file"
      }

      for _pass in 1 2 3; do
        pending_out=$(memo spool list --dir "$vault" --paths-only)
        pending=()
        if [[ -n "$pending_out" ]]; then
          mapfile -t pending <<<"$pending_out"
        fi
        if [[ ''${#pending[@]} -eq 0 ]]; then
          echo "memory-dream: no pending spool batches"
          exit 0
        fi

        eligible=()
        skipped_capped=0
        for rel in "''${pending[@]}"; do
          tries=$(jq -r --arg k "$rel" '.[$k] // 0' "$retry_file")
          if (( tries >= max_retries )); then
            echo "memory-dream: skipping $rel after $tries failed attempts (fix or prune manually)" >&2
            skipped_capped=$((skipped_capped + 1))
          else
            eligible+=("$rel")
          fi
        done

        if [[ ''${#eligible[@]} -eq 0 ]]; then
          echo "memory-dream: $skipped_capped spool batch(es) reached retry cap ($max_retries)" >&2
          exit 1
        fi

        manifest="$tmp_dir/manifest-$_pass.txt"
        digest="$tmp_dir/digest-$_pass.md"
        prompt_file="$tmp_dir/prompt-$_pass.md"

        memo spool render \
          --dir "$vault" \
          --max-bytes "$max_bytes" \
          --manifest-out "$manifest" \
          "''${eligible[@]}" > "$digest"

        if [[ ! -s "$manifest" ]]; then
          exit 0
        fi

        if [[ "$dry_run" == true ]]; then
          echo "memory-dream dry-run: would process $(wc -l < "$manifest" | tr -d ' ') batch(es), $(wc -c < "$digest" | tr -d ' ') bytes:"
          cat "$manifest"
          exit 0
        fi

        {
          cat ${lib.escapeShellArg "${dreamPrompt}"}
          printf '\n## Harvested transcripts\n\n'
          cat "$digest"
        } > "$prompt_file"

        omp_args=(-p --no-session --cwd "$vault")
        if [[ -n "$model" ]]; then
          omp_args+=(--model "$model")
        fi

        if ! omp "''${omp_args[@]}" "@$prompt_file"; then
          echo "memory-dream: omp failed; keeping spool batches for retry" >&2
          update_retries bump "$manifest"
          exit 1
        fi

        if ! memo lint --dir "$vault"; then
          echo "memory-dream: memo lint reported errors; keeping spool batches for retry" >&2
          update_retries bump "$manifest"
          exit 1
        fi

        memo spool prune --dir "$vault" --manifest "$manifest"
        update_retries clear "$manifest"
      done
    '';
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

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${hmCfg.home.homeDirectory}/wiki";
      defaultText = lib.literalExpression ''"''${config.home-manager.users.''${host.user}.home.homeDirectory}/wiki"'';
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
          default = true;
          description = "Periodically harvest local agy/omp/claude transcripts into immutable ~/wiki/spool/*.json batches.";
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
    my.ai.extraInstructions = builtins.readFile ./instructions.md;

    home-manager.users.${host.user} = lib.mkMerge [
      {
        home = {
          packages = [ wrappedMemo ] ++ lib.optional cfg.obsidianSync.enable cfg.obsidianSync.package;

          sessionVariables = {
            MEMORY_DIR = cfg.dataDir;
            MEMO_RUMDL_CONFIG = "${rumdlConfig}";
            MEMO_VALE_CONFIG = "${valeConfig}";
            MEMO_TYPOS_CONFIG = "${typosConfig}";
          };

          file = {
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
            StandardOutPath = "${hmCfg.xdg.stateHome}/obsidian-sync.log";
            StandardErrorPath = "${hmCfg.xdg.stateHome}/obsidian-sync.log";
          };
        };
      })
      (lib.mkIf (dreamCfg.harvest.enable && host.isDarwin) {
        launchd.agents.memory-harvest = {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe harvestBin) ];
            StartInterval = dreamCfg.harvest.intervalSeconds;
            StandardOutPath = "${hmCfg.xdg.stateHome}/memo-harvest.log";
            StandardErrorPath = "${hmCfg.xdg.stateHome}/memo-harvest.log";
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
            StandardOutPath = "${hmCfg.xdg.stateHome}/memo-dream.log";
            StandardErrorPath = "${hmCfg.xdg.stateHome}/memo-dream.log";
          };
        };
      })
      (lib.mkIf (cfg.obsidianSync.enable && host.isNixos) {
        systemd.user.services.obsidian-sync = {
          Unit = {
            Description = "Continuous headless Obsidian Sync for OKF memory vault";
            After = [ "network-online.target" ];
            ConditionPathExists = "${hmCfg.xdg.configHome}/obsidian-headless/auth_token";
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
