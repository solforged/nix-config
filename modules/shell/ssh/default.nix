{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ssh;
  opCfg = config.my.onePassword;
  hmCfg = config.home-manager.users.${host.user};
  hmLib = inputs.home-manager.lib.hm;

  useOpAgent = opCfg.enable && opCfg.sshAgent;
  ternAuthorizedKeys = config.my.identity.phoneTernKeys ++ config.my.identity.fleetSshKeys;

  # Quotes are required around the macOS path because OpenSSH splits unquoted
  # directive values on whitespace ("Group Containers").
  opIdentityAgent =
    if host.isDarwin then
      ''"~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"''
    else
      "~/.1password/agent.sock";

  fleetHosts = [
    "amarna"
    "aster"
    "hyperion"
    "sigil"
  ];

  ternAuthorizedKeysFile = pkgs.writeText "tern-authorized-keys" (
    lib.concatStringsSep "\n" ternAuthorizedKeys + "\n"
  );

  syncAuthorizedKeys = pkgs.writeShellApplication {
    name = "nix-config-sync-authorized-keys";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = ''
      ssh_dir=${lib.escapeShellArg "${hmCfg.home.homeDirectory}/.ssh"}
      auth_keys="$ssh_dir/authorized_keys"

      install -d -m 700 "$ssh_dir"
      if [ -L "$auth_keys" ]; then
        printf 'error: refusing to modify symlinked %s\n' "$auth_keys" >&2
        exit 1
      fi
      if [ ! -e "$auth_keys" ]; then
        install -m 600 /dev/null "$auth_keys"
      else
        chmod 600 "$auth_keys"
      fi

      while IFS= read -r key; do
        [ -n "$key" ] || continue
        if ! grep -Fqx -- "$key" "$auth_keys"; then
          if [ -s "$auth_keys" ] && [ -n "$(tail -c 1 "$auth_keys")" ]; then
            printf '\n' >>"$auth_keys"
          fi
          printf '%s\n' "$key" >>"$auth_keys"
        fi
      done <${ternAuthorizedKeysFile}
    '';
  };
in
{
  options.my.ssh = {
    enable = lib.mkEnableOption "OpenSSH client configuration";

    fleetAliases = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Add outbound Tailscale SSH host aliases for fleet machines (controller hosts only).";
    };
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${host.user} = {
      home.activation.ternAuthorizedKeys = lib.mkIf (ternAuthorizedKeys != [ ]) (
        hmLib.dag.entryAfter [ "linkGeneration" ] ''
          run ${lib.getExe syncAuthorizedKeys}
        ''
      );

      programs.ssh = {
        enable = true;
        enableDefaultConfig = false;
        # Use stock /usr/bin/ssh on macOS and system OpenSSH on NixOS (never
        # shadow macOS OpenSSH or run a second ssh-agent alongside 1Password).
        package = null;
        includes = [
          "config.d/*"
          "config.local"
        ];

        settings = {
          "github.com" = {
            HostName = "github.com";
            User = "git";
          };

          "*" = {
            ForwardAgent = "no";
            HashKnownHosts = "no";
            ServerAliveInterval = 60;
            ServerAliveCountMax = 3;
            ControlMaster = "auto";
            ControlPersist = "10m";
            ControlPath = "~/.ssh/cm-%C";
          }
          // (
            if useOpAgent then
              {
                IdentityAgent = opIdentityAgent;
              }
            else
              {
                AddKeysToAgent = "yes";
                IdentitiesOnly = "yes";
              }
          );
        }
        // lib.optionalAttrs cfg.fleetAliases (
          lib.genAttrs fleetHosts (name: {
            HostName = "${name}.ostrich-rigel.ts.net";
            User = host.user;
            Port = 22;
          })
        );
      };
    };
  };
}
