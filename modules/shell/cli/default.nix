{
  config,
  hmLib,
  lib,
  mkMutableConfig,
  pkgs,
  ...
}:
let
  cfg = config.my.cli;

  naviCheats = [
    "files-text.cheat"
    "macos-ops.cheat"
    "nix-config.cheat"
    "secrets-ssh.cheat"
    "vcs.cheat"
  ];
in
{
  imports = [ ./nix.nix ];

  options.my.cli = {
    enable = lib.mkEnableOption "core cross-platform CLI utilities, offline cheatsheets, Jujutsu, Lazygit, and scratch Python/uv runtime";

    btopPackage = lib.mkPackageOption pkgs "btop" {
      example = "pkgs.btop-cuda";
      extraDescription = "Use the CUDA variant on NVIDIA hosts.";
    };
  };

  config = lib.mkIf cfg.enable {
    hm = {
      home = {
        # python3 and uv are a scratch runtime for one-off scripts (`uv run --with`);
        # project toolchains belong in each repository's flake.nix devShell.
        packages = [
          pkgs.gh
          pkgs.hk
          pkgs.moor
          pkgs.navi
          pkgs.python3
          pkgs.tealdeer
          pkgs.uv
          pkgs.yq-go
        ];

        sessionVariables = {
          PAGER = "moor";
          MANPAGER = "moor";
          # Use the terminal's 16-color palette and fg/bg for moor's own
          # highlighting while passing through ANSI escapes from bat/delta.
          MOOR = "-colors 16 -terminal-fg";
          TEALDEER_CONFIG_DIR = "${config.hm.xdg.configHome}/tealdeer";
          NAVI_CONFIG = "${config.hm.xdg.configHome}/navi/config.yaml";
          NAVI_PATH = "${config.hm.xdg.configHome}/navi/cheats";
        };

        activation = {
          # Keep ~/.config/gh/config.yml writable so `gh config set` works while
          # defaulting GitHub CLI operations to SSH.
          ghConfig = mkMutableConfig {
            path = "${config.hm.xdg.configHome}/gh/config.yml";
            format = "yaml";
            defaults.git_protocol = "ssh";
            mode = "600";
          };

          # Pre-create the tealdeer cache directory so offline custom pages work
          # before the first `tldr --update`.
          tealdeerCacheDir = hmLib.dag.entryAfter [ "linkGeneration" ] ''
            run mkdir -p ${lib.escapeShellArg "${config.hm.xdg.cacheHome}/tealdeer/tldr-pages"}
          '';
        };
      };

      xdg.configFile = {
        "tealdeer/config.toml".source = ./tealdeer/config.toml;
        "tealdeer/pages" = {
          source = ./tealdeer/pages;
          recursive = true;
        };
        "navi/config.yaml".source = ./navi/config.yaml;
      }
      // builtins.listToAttrs (
        map (name: {
          name = "navi/cheats/${name}";
          value.source = ./navi/cheats/${name};
        }) naviCheats
      );

      programs = {
        bat = {
          enable = true;
          config.theme = "ansi";
        };

        btop = {
          enable = true;
          package = cfg.btopPackage;
          settings = {
            color_theme = "TTY";
            theme_background = false;
            vim_keys = true;
            rounded_corners = true;
            terminal_sync = true;
            proc_mem_bytes = true;
            update_ms = 2000;
          };
        };

        eza = {
          enable = true;
          enableZshIntegration = config.my.zsh.enable;
          git = true;
          icons = "auto";
        };

        fd.enable = true;
        jq.enable = true;
        ripgrep.enable = true;

        jujutsu = {
          enable = true;
          settings.ui.default-command = "log";
        };

        lazygit = {
          enable = true;
          enableZshIntegration = false;
          settings = {
            git.diffRenderers = [
              {
                colorArg = "always";
                command = "delta --paging=never";
              }
            ];
            gui.theme = {
              activeBorderColor = [
                "cyan"
                "bold"
              ];
              inactiveBorderColor = [ "default" ];
              searchingActiveBorderColor = [
                "yellow"
                "bold"
              ];
              optionsTextColor = [ "blue" ];
              unstagedChangesColor = [ "red" ];
              defaultFgColor = [ "default" ];
            };
          };
        };

        zsh.shellAliases = lib.mkIf config.my.zsh.enable {
          cat = "bat";
        };
      };
    };
  };
}
