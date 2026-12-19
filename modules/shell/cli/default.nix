{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.cli;
  gitCfg = config.my.git;
  identity = config.my.identity;
  opCfg = config.my.onePassword;
  hmCfg = config.home-manager.users.${host.user};
  hmLib = inputs.home-manager.lib.hm;
  mkMutableConfig = import ../../../lib/mkMutableConfig.nix { inherit hmLib lib pkgs; };

  expandHome =
    path:
    if lib.hasPrefix "~/" path then
      "${hmCfg.home.homeDirectory}/${lib.removePrefix "~/" path}"
    else
      path;

  signingKeyValue =
    if gitCfg.signingKey == null || gitCfg.signingKey == "" then null else expandHome gitCfg.signingKey;

  useOpSshSign = opCfg.enable && opCfg.sshAgent;
  opSshSign =
    if !useOpSshSign then
      null
    else if host.isDarwin then
      "/Applications/1Password.app/Contents/MacOS/op-ssh-sign"
    else if host.isNixos then
      lib.getExe' pkgs._1password-gui "op-ssh-sign"
    else
      null;

  allowedSigners = identity.gitSigningKeys ++ identity.phoneSigningKeys;
  hasAllowedSigners = allowedSigners != [ ];
  allowedSignersPath = "${hmCfg.xdg.configHome}/git/allowed_signers";

  naviCheats = [
    "files-text.cheat"
    "macos-ops.cheat"
    "nix-config.cheat"
    "secrets-ssh.cheat"
    "vcs.cheat"
  ];
in
{
  options.my.cli = {
    enable = lib.mkEnableOption "core cross-platform CLI utilities, offline cheatsheets, Jujutsu, Lazygit, and scratch Python/uv runtime";

    btopPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.btop;
      defaultText = lib.literalExpression "pkgs.btop";
      description = "btop package to install (override to pkgs.btop-cuda on NVIDIA hosts).";
    };
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${host.user} = {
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
          TEALDEER_CONFIG_DIR = "${hmCfg.xdg.configHome}/tealdeer";
          NAVI_CONFIG = "${hmCfg.xdg.configHome}/navi/config.yaml";
          NAVI_PATH = "${hmCfg.xdg.configHome}/navi/cheats";
        };

        activation = {
          # Keep ~/.config/gh/config.yml writable so `gh config set` works while
          # defaulting GitHub CLI operations to SSH.
          ghConfig = mkMutableConfig {
            path = "${hmCfg.xdg.configHome}/gh/config.yml";
            format = "yaml";
            defaults.git_protocol = "ssh";
            mode = "600";
          };

          # Pre-create the tealdeer cache directory so offline custom pages work
          # before the first `tldr --update`.
          tealdeerCacheDir = hmLib.dag.entryAfter [ "linkGeneration" ] ''
            run mkdir -p ${lib.escapeShellArg "${hmCfg.xdg.cacheHome}/tealdeer/tldr-pages"}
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

        delta.enableJujutsuIntegration = lib.mkIf gitCfg.enable true;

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
          settings = {
            user = {
              name = identity.gitName;
              email = identity.gitEmail;
            };
            ui.default-command = "log";
            signing = {
              behavior = "drop";
              backend = "ssh";
            }
            // lib.optionalAttrs (signingKeyValue != null) {
              key = signingKeyValue;
            }
            // lib.optionalAttrs (opSshSign != null || hasAllowedSigners) {
              backends.ssh =
                lib.optionalAttrs (opSshSign != null) {
                  program = opSshSign;
                }
                // lib.optionalAttrs hasAllowedSigners {
                  allowed-signers = allowedSignersPath;
                };
            };
            revsets = lib.optionalAttrs gitCfg.requireSignedPush {
              git-sign-on-push = "~signed() & mine()";
            };
          };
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
