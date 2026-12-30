{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.git;
  identity = config.my.identity;
  opCfg = config.my.onePassword;

  expandHome =
    path:
    if lib.hasPrefix "~/" path then
      "${config.hm.home.homeDirectory}/${lib.removePrefix "~/" path}"
    else
      path;

  signingKeyValue =
    if cfg.signingKey == null || cfg.signingKey == "" then null else expandHome cfg.signingKey;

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
  allowedSignersPath = "${config.hm.xdg.configHome}/git/allowed_signers";

  gitSignPkg = pkgs.replaceVarsWith {
    name = "nix-config-git-sign";
    src = ./git-sign;
    dir = "bin";
    isExecutable = true;
    replacements = {
      git = lib.getExe pkgs.git;
    };
  };

  prePushHook = pkgs.replaceVarsWith {
    name = "git-pre-push";
    src = ./pre-push;
    isExecutable = true;
    replacements = {
      gitleaks = lib.getExe pkgs.gitleaks;
    };
  };
in
{
  options.my.git = {
    enable = lib.mkEnableOption "Git and Delta VCS configuration";

    requireSignedPush = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Install the global Git pre-push hook (gitleaks everywhere, strict signed pushes on target repos).";
    };

    signingKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = identity.githubSigningKey;
      defaultText = lib.literalExpression "config.my.identity.githubSigningKey";
      description = "SSH public key literal or path used to sign Git commits (supports leading ~/ ).";
    };
  };

  config = lib.mkIf cfg.enable {
    hm = {
      home.packages = [
        gitSignPkg
        pkgs.gitleaks
      ];

      xdg.configFile."git/allowed_signers" = lib.mkIf hasAllowedSigners {
        text =
          lib.concatMapStringsSep "\n" (key: ''${identity.gitEmail} namespaces="git" ${key}'') allowedSigners
          + "\n";
      };

      programs = {
        git = {
          enable = true;

          settings = {
            user = {
              name = identity.gitName;
              email = identity.gitEmail;
            }
            // lib.optionalAttrs (signingKeyValue != null) {
              signingkey = signingKeyValue;
            };

            init.defaultBranch = "main";
            pull.rebase = true;
            rebase = {
              autoStash = true;
              autoSquash = true;
              updateRefs = true;
            };
            fetch = {
              prune = true;
              pruneTags = true;
            };
            push.autoSetupRemote = true;
            column.ui = "auto";

            # Sign outgoing commits in one tap, then push; arguments pass to git push.
            # Exposing `sign` as an alias lets per-repository includeIf blocks override it.
            alias = {
              sign = lib.mkDefault "!${gitSignPkg}/bin/nix-config-git-sign";
              sp = "!git sign && git push";
            };

            # A config-based hook runs alongside each repository's own hooks,
            # unlike programs.git.hooks, whose global core.hooksPath disables
            # .git/hooks and the hook frameworks that install there.
            hook = lib.mkIf cfg.requireSignedPush {
              nix-config-pre-push = {
                event = "pre-push";
                command = "${prePushHook}";
              };
            };

            merge.conflictStyle = "zdiff3";
            diff = {
              algorithm = "histogram";
              colorMoved = "default";
              mnemonicPrefix = true;
              renames = true;
            };
            rerere = {
              enabled = true;
              autoUpdate = true;
            };
            commit = {
              verbose = true;
              # Keep local commits unsigned so AI agents never trip biometric prompts.
              gpgsign = lib.mkDefault false;
            };
            tag = {
              gpgsign = lib.mkDefault false;
              sort = "version:refname";
            };
            branch.sort = "-committerdate";

            gpg = {
              format = "ssh";
            }
            // lib.optionalAttrs (opSshSign != null || hasAllowedSigners) {
              ssh =
                lib.optionalAttrs (opSshSign != null) {
                  program = opSshSign;
                }
                // lib.optionalAttrs hasAllowedSigners {
                  allowedSignersFile = allowedSignersPath;
                };
            };
          };

          ignores = [
            ".DS_Store"
            "._*"
            ".direnv/"
            "result"
            "result-*"
            "**/.claude/.cc-writes/"
            "**/.claude/worktrees/"
            "**/.claude/settings.local.json"
          ];
        };

        delta = {
          enable = true;
          enableGitIntegration = true;
          options = {
            navigate = true;
            line-numbers = true;
            syntax-theme = "ansi";
          };
        };
      };
    };
  };
}
