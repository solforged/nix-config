{
  config,
  hmLib,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ssh;
  opCfg = config.my.onePassword;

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
    "nineveh"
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
    runtimeEnv = {
      SSH_DIR = "${config.hm.home.homeDirectory}/.ssh";
      MANAGED_KEYS = "${ternAuthorizedKeysFile}";
    };
    text = builtins.readFile ./sync-authorized-keys.sh;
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
    hm = {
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
