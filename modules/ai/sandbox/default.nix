# temenos runs omp in a NixOS microVM that reaches the host only over vsock (vfkit
# on macOS, cloud-hypervisor on Linux). Every session shares one warm VM and gets
# its own namespace, network policy, and memory setting. The host's omp auth-gateway
# makes the LLM calls, so no credential enters the VM. --darwin runs omp on macOS
# itself, under nono, with the same access and the same gateway.
{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  aiCfg = config.my.ai;
  cfg = aiCfg.sandbox;
  ompPkg = aiCfg.omp.package;
  nonoPkg = inputs.llm-agents.packages.${host.system}.nono;
  secretPolicy = import ./policy.nix { inherit host lib; };

  # Evaluated, not built: the CLI builds them in the background after a switch, so a Linux
  # builder that is down never blocks one.
  guest = import ./guest.nix { inherit inputs lib host; };
  guestHome = import ./home.nix { inherit inputs lib host; };

  expandHome =
    p: if lib.hasPrefix "~/" p then "${config.hm.home.homeDirectory}/${lib.removePrefix "~/" p}" else p;

  deniedPaths = map expandHome (secretPolicy.secretFiles ++ secretPolicy.secretDirs);

  # What every --darwin session may use on macOS. The CLI adds the session's own folders,
  # network, and environment; see nativeLaunch.
  nonoProfile = pkgs.writeText "temenos-nono-profile.json" (
    builtins.toJSON {
      extends = "default";
      meta = {
        name = "temenos-darwin";
        description = "Base profile for temenos --darwin";
      };
      groups.include = [
        "nix_runtime"
        "git_config"
        "node_runtime"
        "bun_runtime"
        "python_runtime"
        "rust_runtime"
      ];
      filesystem = {
        read = [
          "/nix/store"
          "/etc/profiles"
          "/run/current-system"
          "${config.hm.home.homeDirectory}/.gitconfig"
          "${config.hm.xdg.configHome}/git"
          "${config.hm.xdg.configHome}/nix"
        ];
        deny = deniedPaths;
      };
      workdir.access = "none";
    }
  );

  llamaPkg = lib.optionalAttrs aiCfg.local.glimmer.enable {
    TEMENOS_LLAMA_BIN = lib.getExe (import ../local/llama.nix { inherit pkgs; });
  };

  daemonBin = pkgs.writeShellApplication {
    name = "temenos-daemon";
    runtimeInputs = [ pkgs.nodejs ];
    runtimeEnv = {
      TEMENOS_BROKER_PORT = toString cfg.brokerPort;
      TEMENOS_GATEWAY_PORT = toString cfg.gatewayPort;
      TEMENOS_GH_BIN = lib.getExe pkgs.gh;
      TEMENOS_HOST_NAME = host.name;
      TEMENOS_LOG_DIR = config.hm.xdg.stateHome;
      TEMENOS_NH_BIN = lib.getExe pkgs.nh;
      TEMENOS_PREPARE_BIN = "/etc/profiles/per-user/${host.user}/bin/temenos";
      TEMENOS_KEEP_WARM = lib.boolToString cfg.keepWarm;
    }
    // lib.optionalAttrs (ompPkg != null) {
      TEMENOS_OMP_BIN = lib.getExe ompPkg;
    }
    // lib.optionalAttrs config.my.bulla.enable (
      {
        TEMENOS_BULLA_SOCK = config.my.bulla._resolvedTemenosSocket;
        TEMENOS_BULLA_AGENT_SOCK = config.my.bulla._resolvedAgentSocket;
      }
      // lib.optionalAttrs (config.my.identity.bullaAuthKey != null) {
        TEMENOS_BULLA_PUBKEY = config.my.identity.bullaAuthKey;
      }
    )
    // llamaPkg;
    text = ''
      exec node ${./lib}/proxy.mjs "$@"
    '';
  };

  vsockConnectBin = pkgs.writeShellApplication {
    name = "temenos-vsock-connect";
    runtimeInputs = [ pkgs.nodejs ];
    text = ''
      exec node ${./lib}/vsock-connect.mjs "$@"
    '';
  };

  # A derivation file needed at runtime without making the switch build its output. The
  # source context keeps the .drv and its input closure in the store; the CLI builds its
  # output on demand, from the exact inputs this configuration was evaluated with.
  keepDrv =
    drv:
    let
      path = builtins.unsafeDiscardStringContext drv.drvPath;
    in
    builtins.appendContext path {
      "${path}" = {
        path = true;
      };
    };

  hypervisorPackages =
    if host.isDarwin then
      [ pkgs.vfkit ]
    else
      [
        pkgs.cloud-hypervisor
        pkgs.virtiofsd
      ];

  temenosBin = pkgs.writeShellApplication {
    name = "temenos";
    runtimeInputs = [
      daemonBin
      vsockConnectBin
      nonoPkg
      pkgs.bun
      pkgs.coreutils
      pkgs.e2fsprogs
      pkgs.git
      pkgs.openssh
      pkgs.socat
    ]
    ++ hypervisorPackages
    ++ lib.optional (ompPkg != null) ompPkg
    ++ lib.optional (aiCfg.ovnfs.enable && aiCfg.ovnfs.package != null) aiCfg.ovnfs.package;

    runtimeEnv = {
      TEMENOS_DAEMON_BIN = lib.getExe daemonBin;
      TEMENOS_VSOCK_CONNECT_BIN = lib.getExe vsockConnectBin;
      TEMENOS_NONO_BIN = lib.getExe nonoPkg;
      TEMENOS_NONO_PROFILE = "${nonoProfile}";
      TEMENOS_MKFS_EXT4_BIN = lib.getExe' pkgs.e2fsprogs "mkfs.ext4";
      TEMENOS_SOCAT_BIN = lib.getExe pkgs.socat;
      TEMENOS_SSH_BIN = lib.getExe' pkgs.openssh "ssh";
      TEMENOS_SSH_KEYGEN_BIN = lib.getExe' pkgs.openssh "ssh-keygen";
      TEMENOS_GATEWAY_PORT = toString cfg.gatewayPort;
      TEMENOS_DENIED = lib.concatStringsSep ":" deniedPaths;
      TEMENOS_WIKI = aiCfg.memory.dataDir;
      TEMENOS_AGENTS = "${aiCfg.instructions}";
      TEMENOS_GUEST_IMAGE = builtins.unsafeDiscardStringContext guest.bundle.outPath;
      TEMENOS_GUEST_IMAGE_DRV = keepDrv guest.bundle;
      TEMENOS_GUEST_PROFILE = builtins.unsafeDiscardStringContext guestHome.profile.outPath;
      TEMENOS_GUEST_PROFILE_DRV = keepDrv guestHome.profile;
      TEMENOS_GUEST_FILES = builtins.unsafeDiscardStringContext guestHome.files.outPath;
      TEMENOS_GUEST_FILES_DRV = keepDrv guestHome.files;
      TEMENOS_KEEP_WARM = lib.boolToString cfg.keepWarm;
      TEMENOS_VCPU = toString cfg.vcpu;
      TEMENOS_MEM = toString cfg.mem;
    }
    // lib.optionalAttrs host.isDarwin {
      TEMENOS_VFKIT_BIN = lib.getExe pkgs.vfkit;
    }
    // lib.optionalAttrs host.isNixos {
      TEMENOS_CH_BIN = lib.getExe pkgs.cloud-hypervisor;
      TEMENOS_VIRTIOFSD_BIN = lib.getExe pkgs.virtiofsd;
    }
    // lib.optionalAttrs (ompPkg != null) {
      TEMENOS_OMP_BIN = lib.getExe ompPkg;
    };

    # By default Bun runs `preload` scripts from the bunfig.toml in the current directory
    # and reads its .env. Agents can write both, and this runs outside the sandbox.
    text = ''
      exec bun --config=/dev/null --no-env-file ${./lib}/cli.mjs "$@"
    '';
  };

  # Commands that manage omp itself run on the host. Everything else is, or may be, an
  # agent and goes to the sandbox, including commands this list does not know.
  ompLauncher = pkgs.writeShellApplication {
    name = "omp";
    text = ''
      case "''${1:-}" in
        ${lib.concatStringsSep " | " (lib.importJSON ./lib/omp-commands.json).host} | -h | --help | -v | --version)
          exec ${lib.getExe ompPkg} "$@"
          ;;
        *)
          exec ${lib.getExe temenosBin} omp "$@"
          ;;
      esac
    '';
  };

  # The omp package (completions included) with the launcher as `omp`.
  sandboxedOmp = pkgs.symlinkJoin {
    name = "omp-sandboxed";
    paths = [ ompPkg ];
    postBuild = ''
      mv "$out/bin/omp" "$out/bin/omp-host"
      ln -s ${lib.getExe ompLauncher} "$out/bin/omp"
    '';
  };

  guestOutPath = builtins.unsafeDiscardStringContext guest.bundle.outPath;
  guestProfileOutPath = builtins.unsafeDiscardStringContext guestHome.profile.outPath;
  guestFilesOutPath = builtins.unsafeDiscardStringContext guestHome.files.outPath;

  triggerPrepareBin = pkgs.writeShellApplication {
    name = "temenos-trigger-prepare";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.nodejs
    ];
    text = ''
      guest_link=${lib.escapeShellArg "${config.hm.xdg.stateHome}/temenos/guest"}
      profile_link=${lib.escapeShellArg "${config.hm.xdg.stateHome}/temenos/profile"}
      files_link=${lib.escapeShellArg "${config.hm.xdg.stateHome}/temenos/files"}
      if [ "$(readlink "$guest_link" 2>/dev/null || true)" = ${lib.escapeShellArg guestOutPath} ] &&
        [ "$(readlink "$profile_link" 2>/dev/null || true)" = ${lib.escapeShellArg guestProfileOutPath} ] &&
        [ "$(readlink "$files_link" 2>/dev/null || true)" = ${lib.escapeShellArg guestFilesOutPath} ]; then
        exit 0
      fi
      exec node -e '
        const fs = require("node:fs");
        const net = require("node:net");
        const sock = process.argv[1];
        const deadline = Date.now() + 3000;
        const trySend = () => {
          if (!fs.existsSync(sock)) {
            if (Date.now() < deadline) return setTimeout(trySend, 100);
            return process.exit(0);
          }
          const conn = net.connect(sock, () => conn.write("{\"op\":\"prepare\"}\n"));
          conn.setTimeout(2000, () => {
            conn.destroy();
            process.exit(0);
          });
          conn.once("data", () => {
            conn.destroy();
            process.exit(0);
          });
          conn.once("error", () => {
            if (Date.now() < deadline) return setTimeout(trySend, 100);
            process.exit(0);
          });
        };
        trySend();
      ' ${lib.escapeShellArg "${config.hm.xdg.stateHome}/temenos/r/ctl.sock"}
    '';
  };
in
{
  options.my.ai.sandbox = {
    enable = lib.mkEnableOption "temenos, which runs omp in a NixOS microVM";

    brokerPort = lib.mkOption {
      type = lib.types.port;
      default = 8765;
      description = "Loopback TCP port for the host omp auth-broker, which only the gateway talks to.";
    };

    gatewayPort = lib.mkOption {
      type = lib.types.port;
      default = 8766;
      description = "Loopback TCP port for the host omp auth-gateway that makes LLM calls for temenos.";
    };

    ompByDefault = lib.mkOption {
      type = lib.types.bool;
      default = host.isDarwin;
      defaultText = lib.literalExpression "host.isDarwin";
      description = ''
        Whether `omp` starts in the sandbox, with `omp-host` for running it directly.
      '';
    };

    keepWarm = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether temenos-daemon proactively boots and seeds the warm microVM at login
        and after switches. Disable on laptops to start the VM on demand instead.
      '';
    };

    vcpu = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = "Virtual CPUs allocated to the warm temenos NixOS microVM.";
    };

    mem = lib.mkOption {
      type = lib.types.ints.positive;
      default = 8192;
      description = ''
        Most memory in MiB the warm temenos microVM may use. The host only backs what the
        guest has touched (under 1 GiB when idle), so this is a ceiling, not a reservation.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    my.ai.omp.command = lib.mkIf (cfg.ompByDefault && ompPkg != null) sandboxedOmp;

    hm = lib.mkMerge [
      {
        home = {
          packages = [
            temenosBin
            daemonBin
            nonoPkg
          ];

          # Ask the running daemon to prebuild the guest image and session home
          # in the background when a switch changes either output path.
          activation.temenosPrepare =
            inputs.home-manager.lib.hm.dag.entryAfter
              [ (if host.isDarwin then "setupLaunchAgents" else "reloadSystemd") ]
              ''
                if [ ! -v DRY_RUN ]; then
                  ${lib.getExe triggerPrepareBin} || true
                fi
              '';
        };

        programs.zsh.initContent = lib.mkIf config.my.zsh.enable (
          lib.mkOrder 560 ''
            source ${./zsh.zsh}
          ''
        );
      }
      (lib.mkIf host.isDarwin {
        launchd.agents.temenos-daemon = {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe daemonBin) ];
            EnvironmentVariables = {
              HOME = config.hm.home.homeDirectory;
              XDG_DATA_HOME = config.hm.xdg.dataHome;
              XDG_CACHE_HOME = config.hm.xdg.cacheHome;
            };
            LimitLoadToSessionType = "Aqua";
            RunAtLoad = true;
            KeepAlive = true;
            ThrottleInterval = 10;
            StandardOutPath = "${config.hm.xdg.stateHome}/temenos-daemon.log";
            StandardErrorPath = "${config.hm.xdg.stateHome}/temenos-daemon.log";
          };
        };
      })
      (lib.mkIf host.isNixos {
        systemd.user.services.temenos-daemon = {
          Unit.Description = "Temenos host egress proxy, LLM gateway supervisor, and vsock control daemon";
          Service = {
            ExecStart = lib.getExe daemonBin;
            Restart = "always";
            RestartSec = 2;
          };
          Install.WantedBy = [ "default.target" ];
        };
      })
    ];
  };
}
