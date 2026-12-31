{
  config,
  hmLib,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai.memory;
  ompCfg = config.my.ai.omp;

  pad2 = n: if n < 10 then "0${toString n}" else toString n;

  obsidianSyncBin = import ./obsidian-sync.nix {
    inherit lib pkgs;
    inherit (cfg.obsidianSync) package;
    vault = cfg.dataDir;
  };

  # Copies, because Obsidian on the other devices gets them as files. Unchanged ones stay, so Sync has nothing to send.
  titulusBin = pkgs.writeShellApplication {
    name = "nix-config-titulus-install";
    runtimeInputs = [
      pkgs.diffutils
      pkgs.jq
    ];
    text = ''
      settings=${lib.escapeShellArg cfg.dataDir}/.obsidian
      plugin="$settings/plugins/titulus"
      if [[ ! -d "$settings" ]]; then
        exit 0
      fi

      # Only the first install turns it on: after that, switching it off in Obsidian lasts.
      if [[ ! -e "$plugin/manifest.json" ]]; then
        enabled="$settings/community-plugins.json"
        [[ -e "$enabled" ]] || echo '[]' >"$enabled"
        jq '. - ["titulus"] + ["titulus"]' "$enabled" >"$enabled.new"
        mv "$enabled.new" "$enabled"
      fi

      mkdir -p "$plugin"
      for file in ${cfg.titulus.package}/share/titulus/*; do
        cmp -s "$file" "$plugin/$(basename "$file")" || install -m 644 "$file" "$plugin/"
      done
    '';
  };

  digestBin = pkgs.writeShellApplication {
    name = "nix-config-memory-digest";
    runtimeInputs = [
      cfg.package
      pkgs.flock
    ];
    text = ''
      vault=${lib.escapeShellArg cfg.dataDir}
      if [[ ! -d "$vault" ]]; then
        exit 0
      fi
      state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/nota"
      (umask 077 && mkdir -p "$state_dir")
      exec 9>"$state_dir/digest.flock"
      if ! flock -n 9; then
        exit 0
      fi
      export MEMORY_DIR="$vault"
      exec nota digest \
        --min-age-secs ${toString cfg.digest.minAgeSecs} \
        --lookback-days ${toString cfg.digest.lookbackDays} \
        "$@"
    '';
  };

  renderBin = pkgs.writeShellApplication {
    name = "nix-config-memory-render";
    runtimeInputs = [
      cfg.package
      pkgs.flock
    ];
    text = ''
      vault=${lib.escapeShellArg cfg.dataDir}
      if [[ ! -d "$vault" ]]; then
        exit 0
      fi
      state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/nota"
      (umask 077 && mkdir -p "$state_dir")
      exec 9>"$state_dir/render.flock"
      if ! flock -n 9; then
        exit 0
      fi
      export MEMORY_DIR="$vault"
      exec nota render "$@"
    '';
  };

  compilePrompt = ./compile-prompt.md;

  compileBin = pkgs.writeShellApplication {
    name = "nix-config-memory-compile";
    runtimeInputs = [
      cfg.package
      pkgs.coreutils
      pkgs.flock
    ]
    ++ lib.optional (ompCfg.enable && ompCfg.package != null) ompCfg.package;
    runtimeEnv = {
      COMPILE_USER_PROFILE_BIN = "/etc/profiles/per-user/${host.user}/bin";
      COMPILE_DATA_DIR = cfg.dataDir;
      COMPILE_MAX_BYTES = toString cfg.compile.maxBytes;
      COMPILE_MODEL = if cfg.compile.model != null then cfg.compile.model else "";
      COMPILE_DIGEST = lib.boolToString cfg.digest.enable;
      COMPILE_MIN_AGE_SECS = toString cfg.digest.minAgeSecs;
      COMPILE_LOOKBACK_DAYS = toString cfg.digest.lookbackDays;
      COMPILE_PROMPT = "${compilePrompt}";
    };
    text = builtins.readFile ./compile.sh;
  };
in
{
  options.my.ai.memory = {
    enable = lib.mkEnableOption "Nota personal memory (nota CLI, OKF v0.3 wiki, harness hooks, and headless Obsidian Sync)";

    package = lib.mkOption {
      type = lib.types.package;
      default = inputs.nota.packages.${host.system}.default;
      defaultText = lib.literalExpression "inputs.nota.packages.\${host.system}.default";
      description = "Compiled nota CLI package from the nota flake.";
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.hm.home.homeDirectory}/wiki";
      defaultText = lib.literalExpression ''"''${config.hm.home.homeDirectory}/wiki"'';
      description = "Obsidian-Sync-backed vault holding OKF v0.3 Markdown notes and append-only data/ logs.";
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

    titulus = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Install the Titulus plugin into the vault. Obsidian Sync carries it to
          every other device, phones included, so enable it on one designated host.
        '';
      };

      package = lib.mkOption {
        type = lib.types.package;
        default = inputs.titulus.packages.${host.system}.default;
        defaultText = lib.literalExpression "inputs.titulus.packages.\${host.system}.default";
        description = "Titulus package, with the built plugin in `share/titulus`.";
      };
    };

    digest = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Periodically extract scrubbed local session digests into data/digest/<host>-YYYY-MM.jsonl.";
      };

      intervalMinutes = lib.mkOption {
        type = lib.types.int;
        default = 60;
        description = "Minutes between periodic local digest extractions.";
      };

      minAgeSecs = lib.mkOption {
        type = lib.types.int;
        default = 120;
        description = "Skip session files modified within this many seconds.";
      };

      lookbackDays = lib.mkOption {
        type = lib.types.int;
        default = 14;
        description = "Lookback window in days for previously untracked sessions.";
      };
    };

    render = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Run deterministic single-writer `nota render` on a periodic timer (enable on one designated host to avoid sync conflicts).";
      };

      intervalMinutes = lib.mkOption {
        type = lib.types.int;
        default = 20;
        description = "Minutes between periodic deterministic renders of glossary.md, daily/, notes/index.md, and bounded index.md.";
      };
    };

    compile = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Run nightly single-host OKF v0.3 compilation on this host via omp (enable on one designated host, e.g. amarna).";
      };

      model = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional omp --model role or model ID for background compilation; null uses omp's default model.";
      };

      maxBytes = lib.mkOption {
        type = lib.types.int;
        default = 120000;
        description = "Maximum packed Markdown digest bytes per compile pass.";
      };

      hour = lib.mkOption {
        type = lib.types.int;
        default = 4;
        description = "Local hour (0-23) to run nightly wiki compilation.";
      };

      minute = lib.mkOption {
        type = lib.types.int;
        default = 15;
        description = "Local minute (0-59) to run nightly wiki compilation.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    hm = lib.mkMerge [
      {
        home = {
          packages = [
            cfg.package
            digestBin
            renderBin
          ]
          ++ lib.optional cfg.obsidianSync.enable cfg.obsidianSync.package
          ++ lib.optional (cfg.compile.enable || ompCfg.enable) compileBin;
          sessionVariables.MEMORY_DIR = cfg.dataDir;
        };
      }
      (lib.mkIf cfg.titulus.enable {
        home.activation.titulus = hmLib.dag.entryAfter [ "writeBoundary" ] ''
          run ${lib.getExe titulusBin}
        '';
      })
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
      (lib.mkIf (cfg.obsidianSync.enable && host.isNixos) {
        systemd.user.services.obsidian-sync = {
          Unit = {
            Description = "Continuous headless Obsidian Sync for Nota vault";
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
      (lib.mkIf (cfg.digest.enable && host.isDarwin) {
        launchd.agents.nota-digest = {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe digestBin) ];
            StartInterval = cfg.digest.intervalMinutes * 60;
            StandardOutPath = "${config.hm.xdg.stateHome}/nota-digest.log";
            StandardErrorPath = "${config.hm.xdg.stateHome}/nota-digest.log";
          };
        };
      })
      (lib.mkIf (cfg.digest.enable && host.isNixos) {
        systemd.user = {
          services.nota-digest = {
            Unit.Description = "Extract scrubbed local session digests for Nota";
            Service = {
              Type = "oneshot";
              ExecStart = lib.getExe digestBin;
            };
          };
          timers.nota-digest = {
            Unit.Description = "Periodic scrubbed session digest extraction for Nota";
            Timer = {
              OnBootSec = "5min";
              OnUnitActiveSec = "${toString cfg.digest.intervalMinutes}min";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };
      })
      (lib.mkIf (cfg.render.enable && host.isDarwin) {
        launchd.agents.nota-render = {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe renderBin) ];
            StartInterval = cfg.render.intervalMinutes * 60;
            StandardOutPath = "${config.hm.xdg.stateHome}/nota-render.log";
            StandardErrorPath = "${config.hm.xdg.stateHome}/nota-render.log";
          };
        };
      })
      (lib.mkIf (cfg.render.enable && host.isNixos) {
        systemd.user = {
          services.nota-render = {
            Unit.Description = "Render deterministic Nota Markdown views (daily, glossary, index)";
            Service = {
              Type = "oneshot";
              ExecStart = lib.getExe renderBin;
            };
          };
          timers.nota-render = {
            Unit.Description = "Periodic deterministic Nota Markdown render timer";
            Timer = {
              OnBootSec = "3min";
              OnUnitActiveSec = "${toString cfg.render.intervalMinutes}min";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };
      })
      (lib.mkIf (cfg.compile.enable && host.isDarwin) {
        launchd.agents.nota-compile = {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe compileBin) ];
            StartCalendarInterval = [
              {
                Hour = cfg.compile.hour;
                Minute = cfg.compile.minute;
              }
            ];
            StandardOutPath = "${config.hm.xdg.stateHome}/nota-compile.log";
            StandardErrorPath = "${config.hm.xdg.stateHome}/nota-compile.log";
          };
        };
      })
      (lib.mkIf (cfg.compile.enable && host.isNixos) {
        systemd.user = {
          services.nota-compile = {
            Unit = {
              Description = "Compile uncompiled Nota logs and digests into OKF v0.3 wiki drafts";
              After = [ "network-online.target" ];
            };
            Service = {
              Type = "oneshot";
              ExecStart = lib.getExe compileBin;
            };
          };
          timers.nota-compile = {
            Unit.Description = "Nightly OKF v0.3 wiki compilation timer for Nota";
            Timer = {
              OnCalendar = "*-*-* ${pad2 cfg.compile.hour}:${pad2 cfg.compile.minute}:00";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };
      })
    ];
  };
}
