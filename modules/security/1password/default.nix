{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.onePassword;
  tomlFormat = pkgs.formats.toml { };
  mkKey =
    item:
    {
      inherit item;
    }
    // lib.optionalAttrs (cfg.sshVault != null) {
      vault = cfg.sshVault;
    };
  agentToml = tomlFormat.generate "1password-agent.toml" {
    ssh-keys = map mkKey ([ "GitHub" ] ++ lib.optional cfg.allowFleetSsh "Fleet SSH");
  };
in
{
  options.my.onePassword = {
    enable = lib.mkEnableOption "1Password CLI, optional desktop app, and scoped SSH agent";

    desktop = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Install the 1Password desktop application.";
    };

    sshAgent = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Configure ~/.config/1Password/ssh/agent.toml and enable 1Password SSH agent integration.";
    };

    allowFleetSsh = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Expose the shared Fleet SSH key in the 1Password SSH agent (controller hosts only).";
    };

    sshVault = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional 1Password vault name or UUID scoping SSH agent items (defaults to built-in vaults).";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = !cfg.sshAgent || cfg.desktop;
            message = "my.onePassword.sshAgent requires my.onePassword.desktop = true.";
          }
          {
            assertion = !cfg.allowFleetSsh || cfg.sshAgent;
            message = "my.onePassword.allowFleetSsh requires my.onePassword.sshAgent = true.";
          }
        ];

        home-manager.users.${host.user} = {
          xdg.configFile."1Password/ssh/agent.toml" = lib.mkIf cfg.sshAgent {
            source = agentToml;
          };

          programs.zsh.initContent = lib.mkIf config.my.zsh.enable ''
            source ${./1password-plugins.zsh}
          '';
        };
      }
      (lib.optionalAttrs host.isDarwin {
        assertions = [
          {
            assertion = config.my.darwin.homebrew.enable;
            message = "my.onePassword on macOS requires my.darwin.homebrew.enable = true.";
          }
        ];

        my.darwin.homebrew.casks = [ "1password-cli" ] ++ lib.optional cfg.desktop "1password";
      })
      (lib.optionalAttrs host.isNixos {
        programs = {
          _1password.enable = true;
          _1password-gui = lib.mkIf cfg.desktop {
            enable = true;
            polkitPolicyOwners = [ host.user ];
          };
        };
      })
    ]
  );
}
