{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.bulla;
  bullaPkg = inputs.bulla.packages.${host.system}.bulla;
  seAgentPkg = lib.optionalAttrs host.isDarwin {
    pkg = inputs.bulla.packages.${host.system}.bulla-se-agent;
  };

  homeDir = config.hm.home.homeDirectory;
  # Concrete socket paths avoid shell-variable expansion mismatches between
  # systemd, launchd, OpenSSH config, and pam_rssh.
  runtimeDir = if host.isDarwin then "${homeDir}/Library/Caches/bulla" else "/run/user/1000/bulla";

  agentSocketPath = if cfg.agentSocket != null then cfg.agentSocket else "${runtimeDir}/agent.sock";
  temenosSocketPath =
    if cfg.temenosSocket != null then cfg.temenosSocket else "${runtimeDir}/temenos.sock";
  hardwareSocketPath =
    if cfg.hardwareAgent.socket != null then
      cfg.hardwareAgent.socket
    else if host.isDarwin then
      "${runtimeDir}/se-agent.sock"
    else
      "${runtimeDir}/tpm-agent.sock";

  pendingUrlPath = "${runtimeDir}/pending-url";

  gitSignWrapper = pkgs.writeShellApplication {
    name = "bulla-git-sign";
    runtimeInputs = [
      bullaPkg
      pkgs.openssh
    ];
    text = ''
      export BULLA_HUB_URL=${lib.escapeShellArg cfg.hubUrl}
      exec ${lib.getExe bullaPkg} git-sign "$@"
    '';
  };
in
{
  options.my.bulla = {
    enable = lib.mkEnableOption "Bulla tailnet remote-approval SSH/Git signer client and hardware agents";

    hubUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://nineveh.ostrich-rigel.ts.net:8443";
      description = "HTTPS origin of the Bulla signing hub on the tailnet.";
    };

    agentSocket = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Override Unix socket path for the local Bulla SSH agent shim.";
    };

    temenosSocket = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Override Unix socket path for the host-tagged Temenos sandbox HTTP bridge.";
    };

    useForGitSigning = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Route Git and Jujutsu commit signing through Bulla (`bulla-git-sign`).
        Flip to true once `my.identity.bullaGitSignKey` is provisioned on nineveh.
      '';
    };

    useForFleetSsh = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Route controller fleet SSH and workstation GitHub transport through the
        unattended per-host hardware agent (and sigil GitHub auth through Bulla),
        superseding the 1Password SSH agent.
      '';
    };

    hardwareAgent = {
      enable = lib.mkEnableOption "unattended per-host hardware SSH agent (ssh-tpm-agent on NixOS, bulla-se-agent on macOS)";

      socket = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Override Unix socket path for the unattended hardware SSH agent.";
      };

      seTag = lib.mkOption {
        type = lib.types.str;
        default = "io.sowilo.bulla.se-ssh";
        description = "Keychain application tag for macOS Secure Enclave key lookup.";
      };
    };

    # Read-only resolved paths consumed by ssh, git, sudo, and temenos modules.
    _resolvedAgentSocket = lib.mkOption {
      type = lib.types.str;
      internal = true;
      readOnly = true;
      default = agentSocketPath;
    };

    _resolvedTemenosSocket = lib.mkOption {
      type = lib.types.str;
      internal = true;
      readOnly = true;
      default = temenosSocketPath;
    };

    _resolvedHardwareSocket = lib.mkOption {
      type = lib.types.str;
      internal = true;
      readOnly = true;
      default = hardwareSocketPath;
    };

    _gitSignProgram = lib.mkOption {
      type = lib.types.package;
      internal = true;
      readOnly = true;
      default = gitSignWrapper;
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        hm.home.packages = [
          bullaPkg
          gitSignWrapper
        ]
        ++ lib.optional (host.isDarwin && cfg.hardwareAgent.enable) seAgentPkg.pkg
        ++ lib.optionals (host.isNixos && cfg.hardwareAgent.enable) [
          pkgs.ssh-tpm-agent
        ];

        hm.home.sessionVariables = lib.mkIf (cfg.useForFleetSsh || cfg.useForGitSigning) {
          BULLA_HUB_URL = cfg.hubUrl;
          SSH_AUTH_SOCK = agentSocketPath;
        };
      }

      # NixOS: user systemd services for bulla-agent (+ optional Temenos bridge) and ssh-tpm-agent.
      (lib.optionalAttrs host.isNixos {
        users.users.${host.user} = {
          linger = lib.mkDefault true;
          extraGroups = lib.optional (
            cfg.hardwareAgent.enable && config.security.tpm2.enable
          ) config.security.tpm2.tssGroup;
        };

        hm.systemd.user.services = {
          bulla-agent = {
            Unit = {
              Description = "Bulla tailnet SSH agent shim and Temenos bridge";
              After = [ "network-online.target" ];
            };
            Service = {
              Type = "simple";
              ExecStart = lib.concatStringsSep " " (
                [
                  (lib.getExe bullaPkg)
                  "agent"
                  "--hub"
                  cfg.hubUrl
                  "--socket"
                  agentSocketPath
                  "--pending-file"
                  pendingUrlPath
                ]
                ++ lib.optionals config.my.ai.sandbox.enable [
                  "--temenos-socket"
                  temenosSocketPath
                ]
              );
              Restart = "on-failure";
              RestartSec = 2;
            };
            Install.WantedBy = [ "default.target" ];
          };

          bulla-tpm-agent = lib.mkIf cfg.hardwareAgent.enable {
            Unit = {
              Description = "Unattended per-host TPM2 SSH agent (ssh-tpm-agent)";
            };
            Service = {
              Type = "simple";
              ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p -m 700 ${runtimeDir}";
              ExecStart = "${lib.getExe pkgs.ssh-tpm-agent} -l ${hardwareSocketPath}";
              Restart = "on-failure";
              RestartSec = 2;
            };
            Install.WantedBy = [ "default.target" ];
          };
        };
      })

      # macOS: LaunchAgents supporting both Aqua (desktop) and Background (headless) sessions.
      (lib.optionalAttrs host.isDarwin {
        launchd.user.agents = {
          bulla-agent = {
            environment.HOME = homeDir;
            serviceConfig = {
              Label = "io.sowilo.bulla.agent";
              ProgramArguments = [
                (lib.getExe bullaPkg)
                "agent"
                "--hub"
                cfg.hubUrl
                "--socket"
                agentSocketPath
                "--pending-file"
                pendingUrlPath
              ]
              ++ lib.optionals config.my.ai.sandbox.enable [
                "--temenos-socket"
                temenosSocketPath
              ];
              KeepAlive = true;
              RunAtLoad = true;
              LimitLoadToSessionType = [
                "Aqua"
                "Background"
              ];
              StandardErrorPath = "${homeDir}/Library/Logs/bulla-agent.log";
            };
          };

          bulla-se-agent = lib.mkIf cfg.hardwareAgent.enable {
            environment.HOME = homeDir;
            serviceConfig = {
              Label = "io.sowilo.bulla.se-agent";
              ProgramArguments = [
                (lib.getExe seAgentPkg.pkg)
                "serve"
                "--tag"
                cfg.hardwareAgent.seTag
                "--comment"
                "${host.name}-se"
                "--socket"
                hardwareSocketPath
              ];
              KeepAlive = true;
              RunAtLoad = true;
              LimitLoadToSessionType = [
                "Aqua"
                "Background"
              ];
              StandardErrorPath = "${homeDir}/Library/Logs/bulla-se-agent.log";
            };
          };
        };
      })
    ]
  );
}
