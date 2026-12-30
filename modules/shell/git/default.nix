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
  bullaCfg = config.my.bulla;
  useBullaSign = bullaCfg.enable && bullaCfg.useForGitSigning;
  inherit (config.hm.programs.git) signing;

  effectiveSigningKey =
    if cfg.signingKey != null then
      cfg.signingKey
    else if useBullaSign && identity.bullaGitSignKey != null then
      identity.bullaGitSignKey
    else
      identity.githubSigningKey;

  trustedSigners =
    lib.optional (identity.bullaGitSignKey != null) identity.bullaGitSignKey
    ++ identity.gitSigningKeys
    ++ identity.phoneSigningKeys;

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

  commitMsgHook = pkgs.replaceVarsWith {
    name = "git-commit-msg";
    src = ./commit-msg;
    isExecutable = true;
    replacements = {
      awk = lib.getExe pkgs.gawk;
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

    commitMessageHook = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Install the global Git commit-msg hook enforcing 50-column subjects and 72-column body wrapping.";
    };

    signingKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional explicit SSH public key override for Git user.signingkey (defaults to Bulla canonical key when active, else legacy GitHub key).";
    };
  };

  config = lib.mkIf cfg.enable {
    hm = {
      home.packages = [
        gitSignPkg
        pkgs.gitleaks
      ];

      programs = {
        git = {
          enable = true;

          signing = {
            format = "ssh";
            key = effectiveSigningKey;
            # Keep local commits unsigned so AI agents never trip approval prompts.
            signByDefault = false;
            # Always set: Home Manager defaults to a store path for OpenSSH's
            # ssh-keygen, and this repo never shadows macOS's own OpenSSH.
            signer =
              if useBullaSign then
                lib.getExe bullaCfg._gitSignProgram
              else if !(opCfg.enable && opCfg.sshAgent) then
                "ssh-keygen"
              else if host.isDarwin then
                "/Applications/1Password.app/Contents/MacOS/op-ssh-sign"
              else
                lib.getExe' config.programs._1password-gui.package "op-ssh-sign";
            allowedSigners = lib.concatMapStrings (key: ''
              ${identity.gitEmail} namespaces="git" ${key}
            '') trustedSigners;
          };

          settings = {
            user = {
              name = identity.gitName;
              email = identity.gitEmail;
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
            hook = lib.mkMerge [
              (lib.mkIf cfg.requireSignedPush {
                nix-config-pre-push = {
                  event = "pre-push";
                  command = "${prePushHook}";
                };
              })
              (lib.mkIf cfg.commitMessageHook {
                nix-config-commit-msg = {
                  event = "commit-msg";
                  command = "${commitMsgHook}";
                };
              })
            ];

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
            commit.verbose = true;
            tag.sort = "version:refname";
            branch.sort = "-committerdate";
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
          enableJujutsuIntegration = true;
          options = {
            navigate = true;
            line-numbers = true;
            syntax-theme = "ansi";
            # Terminal colors only, so diffs follow its theme. Delta's own backgrounds
            # are fixed, and it guesses light or dark once, at the start.
            minus-style = "red";
            minus-emph-style = "red reverse";
            plus-style = "green";
            plus-emph-style = "green reverse";
            line-numbers-minus-style = "red";
            line-numbers-plus-style = "green";
            line-numbers-zero-style = "brightblack";
          };
        };

        # Jujutsu itself is enabled by my.cli; its identity and signing follow Git's.
        jujutsu.settings = {
          user = {
            name = identity.gitName;
            email = identity.gitEmail;
          };
          signing = {
            behavior = "drop";
            backend = "ssh";
            key = lib.mkIf (signing.key != null) signing.key;
            backends.ssh = {
              program = signing.signer;
              # Where Home Manager writes programs.git.signing.allowedSigners.
              allowed-signers = lib.mkIf (
                signing.allowedSigners != ""
              ) "${config.hm.xdg.configHome}/git/allowed_signers";
            };
          };
          revsets.git-sign-on-push = lib.mkIf cfg.requireSignedPush "~signed() & mine()";
        };
      };
    };
  };
}
