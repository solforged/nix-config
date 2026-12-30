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

  obsidianSyncBin = pkgs.writeShellApplication {
    name = "nix-config-obsidian-sync";
    runtimeInputs = [
      cfg.obsidianSync.package
      pkgs.jq
    ];
    text = ''
      vault=${lib.escapeShellArg cfg.dataDir}
      if [[ ! -d "$vault" ]] || ! status=$(ob sync-status --path "$vault" --json 2>/dev/null); then
        exit 0
      fi

      # JSON and JSONL belong to "unsupported". --file-types replaces the whole list.
      types=$(jq -er '.fileTypes | if index("unsupported") then "" else . + ["unsupported"] | join(",") end' <<<"$status")
      if [[ -n "$types" ]]; then
        ob sync-config --path "$vault" --file-types "$types"
      fi
      exec ob sync --path "$vault" --continuous
    '';
  };
in
{
  options.my.ai.memory = {
    enable = lib.mkEnableOption "Nota personal memory (nota CLI, harness hooks, and headless Obsidian Sync)";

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
      description = "Obsidian-Sync-backed vault holding plain Markdown notes and append-only data/ logs.";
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
    hm = lib.mkMerge [
      {
        home = {
          packages = [ cfg.package ] ++ lib.optional cfg.obsidianSync.enable cfg.obsidianSync.package;
          sessionVariables.MEMORY_DIR = cfg.dataDir;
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
    ];
  };
}
