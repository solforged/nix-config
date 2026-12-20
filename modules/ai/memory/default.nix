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
  hmCfg = config.home-manager.users.${host.user};

  rumdlConfig = ./rumdl.toml;
  valeConfig = ./vale.ini;
  typosConfig = ../../../.typos.toml;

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

  obsidianSyncBin = pkgs.writeShellApplication {
    name = "nix-config-obsidian-sync";
    runtimeInputs = [
      cfg.obsidianSync.package
      pkgs.jq
    ];
    runtimeEnv.syncVocabulary = lib.boolToString (
      config.my.ai.omp.enable && config.my.ai.local.parakeet.enable
    );
    text = ''
      vault=${lib.escapeShellArg cfg.dataDir}
      if [[ ! -d "$vault" ]] || ! status=$(ob sync-status --path "$vault" --json 2>/dev/null); then
        exit 0
      fi

      # JSON belongs to "unsupported". --file-types replaces the whole list.
      if [[ "$syncVocabulary" == true ]]; then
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

          file.".local/bin/nix-config-memory-wake".source = lib.getExe wakeHookBin;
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
    ];
  };
}
