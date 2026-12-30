{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.zsh;
  homeDir = config.hm.home.homeDirectory;
in
{
  options.my.zsh = {
    enable = lib.mkEnableOption "platform-neutral Zsh shell environment";
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        programs.zsh = {
          enable = true;
          enableGlobalCompInit = false;
          promptInit = "";
        };

        hm = {
          home.sessionVariables = {
            EDITOR = lib.mkDefault "vi";
            VISUAL = lib.mkDefault "vi";
            PAGER = lib.mkDefault "less";
            ATUIN_CONFIG_DIR = "${config.hm.xdg.configHome}/atuin";
            ATUIN_HOME = "${config.hm.xdg.dataHome}/atuin";
          };

          programs = {
            zsh = {
              enable = true;
              dotDir = "${config.hm.xdg.configHome}/zsh";
              cdpath = [ "${homeDir}/src" ];
              dirHashes = {
                src = "${homeDir}/src";
                dl = "${homeDir}/Downloads";
                doc = "${homeDir}/Documents";
                cfg = config.hm.xdg.configHome;
              }
              // lib.optionalAttrs host.isDarwin {
                as = "${homeDir}/Library/Application Support";
                lib = "${homeDir}/Library";
              };
              enableCompletion = true;
              completionInit = ''
                mkdir -p "${config.hm.xdg.cacheHome}/zsh" "${config.hm.xdg.stateHome}/zsh"
                zstyle ':completion:*' matcher-list 'm:{a-z}={A-Za-z}' 'r:|[._-]=* r:|=*' 'l:|=* r:|=*'
                zstyle ':completion:*' use-cache on
                zstyle ':completion:*' cache-path "${config.hm.xdg.cacheHome}/zsh/zcompcache"
                zstyle ':completion:*' menu select
                zstyle ':completion:*' group-name ""
                zstyle ':completion:*:descriptions' format '%F{yellow}-- %d --%f'
                autoload -Uz compinit
                compinit -i -d "${config.hm.xdg.cacheHome}/zsh/zcompdump"
              '';

              history = {
                path = "${config.hm.xdg.stateHome}/zsh/history";
                size = 120000;
                save = 100000;
                append = true;
                share = false;
                ignoreAllDups = true;
                expireDuplicatesFirst = true;
                ignoreSpace = true;
                extended = true;
              };

              envExtra = ''
                source ${./nix-gh-token.zsh}
              '';

              # Re-assert user and Homebrew PATH precedence after macOS /etc/zprofile
              # runs path_helper (which moves /usr/local/bin and /usr/bin to the front).
              profileExtra = lib.mkIf host.isDarwin (
                lib.mkBefore ''
                  typeset -U path PATH
                  path=(
                    "$HOME/.local/bin"
                    /opt/homebrew/bin
                    /opt/homebrew/sbin
                    $path
                  )
                  export PATH
                ''
              );

              initContent = lib.mkMerge [
                # Order matters: rc.zsh selects the emacs keymap that lookup.zsh and
                # abbr.zsh bind into, and abbreviations.zsh calls abbr.zsh's `abbr`.
                (lib.mkOrder 550 ''
                  source ${./rc.zsh}
                  source ${./lookup.zsh}
                  source ${./abbr.zsh}
                  source ${./abbreviations.zsh}
                '')

                ''
                  if command -v navi >/dev/null 2>&1; then
                    eval "$(navi widget zsh)"
                  fi
                  source ${./prompt.zsh}
                ''

                # Load custom Fish-style suggestions and syntax highlighting last so
                # accept widgets wrap everything registered above (fzf, atuin, navi, abbr).
                (lib.mkAfter ''
                  source ${./autosuggest.zsh}
                  source ${./highlighting.zsh}
                '')
              ];
            };

            direnv = {
              enable = true;
              nix-direnv.enable = true;
              enableZshIntegration = true;
              # A sandboxed session can rewrite a project's flake, and direnv would build the
              # result and load it here. Keep the dev shell that was built last until
              # `nix-direnv-reload` asks for another, and say nothing but that one is waiting.
              stdlib = ''
                nix_direnv_manual_reload
              '';
              config.global.log_filter = "nix-direnv: cache (is out of date|does not exist)";
            };

            fzf = {
              enable = true;
              enableZshIntegration = true;
              # Let atuin own Ctrl-R history search; keep fzf on Ctrl-T and Alt-C.
              historyWidget.command = "";
              defaultOptions = [ "--color=16" ];
              colors = {
                bg = "-1";
                "bg+" = "-1";
                border = "8";
                fg = "-1";
                "fg+" = "-1:bold";
                gutter = "-1";
                header = "4";
                hl = "4";
                "hl+" = "6:bold";
                info = "8";
                marker = "2";
                pointer = "6";
                prompt = "4";
                spinner = "6";
              };
            };

            zoxide = {
              enable = true;
              enableZshIntegration = true;
            };

            atuin = {
              enable = true;
              enableZshIntegration = true;
              flags = [ "--disable-up-arrow" ];
              settings = {
                style = "compact";
                inline_height = 20;
                search_mode = "fuzzy";
              };
            };
          };
        };
      }
      (lib.optionalAttrs host.isNixos {
        users.users.${host.user}.shell = pkgs.zsh;
      })
    ]
  );
}
