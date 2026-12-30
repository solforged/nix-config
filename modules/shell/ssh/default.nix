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
    lib.concatMapStrings (key: key + "\n") ternAuthorizedKeys
  );

  # Nix owns one marked block and rewrites it whole, so a key removed from
  # my.identity is revoked on the next switch; lines outside it are left alone.
  syncAuthorizedKeys = pkgs.writeShellApplication {
    name = "nix-config-sync-authorized-keys";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diffutils
      pkgs.gawk
    ];
    text = ''
      ssh_dir=${lib.escapeShellArg "${hmCfg.home.homeDirectory}/.ssh"}
      auth_keys="$ssh_dir/authorized_keys"
      keys=${ternAuthorizedKeysFile}
      begin='# BEGIN nix-config managed keys (rewritten on every switch)'
      end='# END nix-config managed keys'

      install -d -m 700 "$ssh_dir"
      if [ -L "$auth_keys" ]; then
        printf 'error: refusing to modify symlinked %s\n' "$auth_keys" >&2
        exit 1
      fi
      if [ ! -e "$auth_keys" ]; then
        [ -s "$keys" ] || exit 0
        install -m 600 /dev/null "$auth_keys"
      fi

      tmp=$(mktemp "$auth_keys.XXXXXX")
      trap 'rm -f "$tmp"' EXIT

      # Drop the old block and bare copies of managed keys, which the earlier
      # append-only sync wrote unmarked. Refuse a block whose markers were
      # edited rather than guess where it ends.
      if ! awk -v begin="$begin" -v end="$end" -v keys="$keys" '
        BEGIN { while ((getline key < keys) > 0) if (key != "") managed[key] = 1 }
        $0 == begin { if (inside || seen++) exit 2; inside = 1; next }
        $0 == end { if (!inside) exit 2; inside = 0; next }
        inside || ($0 in managed) { next }
        { print }
        END { if (inside) exit 2 }
      ' "$auth_keys" >"$tmp"; then
        printf 'error: malformed nix-config block in %s; fix the markers by hand\n' "$auth_keys" >&2
        exit 1
      fi
      if [ -s "$keys" ]; then
        { printf '%s\n' "$begin"; cat "$keys"; printf '%s\n' "$end"; } >>"$tmp"
      fi

      chmod 600 "$tmp"
      if cmp -s "$tmp" "$auth_keys"; then
        chmod 600 "$auth_keys"
      else
        mv -f "$tmp" "$auth_keys"
      fi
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
      # Runs with an empty key list too, so the block is removed rather than kept.
      home.activation.ternAuthorizedKeys = hmLib.dag.entryAfter [ "linkGeneration" ] ''
        run ${lib.getExe syncAuthorizedKeys}
      '';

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
