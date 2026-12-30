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
  inherit (config.hm.programs.git) signing;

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
      description = "SSH public key literal or path used to sign Git commits.";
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
            key = cfg.signingKey;
            # Keep local commits unsigned so AI agents never trip biometric prompts.
            signByDefault = false;
            # Always set: Home Manager defaults to a store path for OpenSSH's
            # ssh-keygen, and this repo never shadows macOS's own OpenSSH.
            signer =
              if !(opCfg.enable && opCfg.sshAgent) then
                "ssh-keygen"
              else if host.isDarwin then
                "/Applications/1Password.app/Contents/MacOS/op-ssh-sign"
              else
                lib.getExe' config.programs._1password-gui.package "op-ssh-sign";
            allowedSigners = lib.concatMapStrings (key: ''
              ${identity.gitEmail} namespaces="git" ${key}
            '') (identity.gitSigningKeys ++ identity.phoneSigningKeys);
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
