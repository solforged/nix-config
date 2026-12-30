# Temenos: Gondolin-inspired NixOS microVM precinct for omp.
# Runs Linux omp inside a vsock-only microVM (vfkit on macOS, cloud-hypervisor
# on Linux). Every session shares one warm VM and gets its own namespace, network
# policy, and memory setting. The host's omp auth-gateway makes the LLM calls, so
# no credential enters the VM. --darwin (nono) is the native escape hatch.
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

  # Evaluated, not built: the CLI builds it in the background after a switch, so a Linux
  # builder that is down never blocks one.
  guest = import ./guest.nix {
    inherit inputs lib;
    guestSystem = if host.isDarwin then "aarch64-linux" else host.system;
    hostIsDarwin = host.isDarwin;
  };

  expandHome =
    p: if lib.hasPrefix "~/" p then "${config.hm.home.homeDirectory}/${lib.removePrefix "~/" p}" else p;

  deniedPaths = map expandHome (secretPolicy.secretFiles ++ secretPolicy.secretDirs);

  # Native --darwin fallback profile consumed by `nono run --profile`.
  nonoProfile = pkgs.writeText "temenos-nono-profile.json" (
    builtins.toJSON {
      extends = "default";
      meta = {
        name = "temenos-darwin";
        description = "Native host fallback profile for temenos --darwin";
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
        ];
        allow = [
          "${config.hm.home.homeDirectory}/.omp"
          "${config.hm.home.homeDirectory}/.cache"
          "${config.hm.home.homeDirectory}/checkouts"
        ];
        deny = deniedPaths;
      };
      network.block = false;
      workdir.access = "readwrite";
    }
  );

  musePkg = lib.optionalAttrs aiCfg.local.glimmer.enable {
    TEMENOS_MUSE_BIN = lib.getExe (import ../local/muse.nix { inherit pkgs; });
  };
  llamaPkg = lib.optionalAttrs aiCfg.local.glimmerGguf.enable {
    TEMENOS_LLAMA_BIN = lib.getExe (import ../local/llama.nix { inherit pkgs; });
  };

  daemonBin = pkgs.writeShellApplication {
    name = "temenos-daemon";
    runtimeInputs = [ pkgs.nodejs ];
    runtimeEnv = {
      TEMENOS_BROKER_PORT = toString cfg.brokerPort;
      TEMENOS_GATEWAY_PORT = toString cfg.gatewayPort;
    }
    // musePkg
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
      TEMENOS_BROKER_PORT = toString cfg.brokerPort;
      TEMENOS_GATEWAY_PORT = toString cfg.gatewayPort;
      TEMENOS_DENIED = lib.concatStringsSep ":" deniedPaths;
      TEMENOS_WIKI = aiCfg.memory.dataDir;
      TEMENOS_GUEST_IMAGE = builtins.unsafeDiscardStringContext guest.bundle.outPath;
      TEMENOS_GUEST_FLAKE = "path:${inputs.self}";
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
    }
    // lib.optionalAttrs (aiCfg.renderedInstructions != null) {
      TEMENOS_AGENTS_FULL = "${aiCfg.renderedInstructions}";
    }
    // lib.optionalAttrs (aiCfg.instructions != null) {
      TEMENOS_AGENTS_NOMEM = "${aiCfg.instructions}";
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

  # launchd and systemd start this with a bare PATH.
  prepareBin = pkgs.writeShellApplication {
    name = "temenos-prepare";
    text = ''
      export PATH="/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:$PATH"
      exec ${lib.getExe temenosBin} prepare
    '';
  };

  brokerBin = pkgs.writeShellApplication {
    name = "temenos-auth-broker";
    runtimeInputs = lib.optional (ompPkg != null) ompPkg;
    text = ''
      exec omp auth-broker serve --bind=127.0.0.1:${toString cfg.brokerPort}
    '';
  };

  gatewayBin = pkgs.writeShellApplication {
    name = "temenos-auth-gateway";
    runtimeInputs = lib.optional (ompPkg != null) ompPkg;
    runtimeEnv.OMP_AUTH_BROKER_URL = "http://127.0.0.1:${toString cfg.brokerPort}";
    text = ''
      exec omp auth-gateway serve --bind=127.0.0.1:${toString cfg.gatewayPort}
    '';
  };
in
{
  options.my.ai.sandbox = {
    enable = lib.mkEnableOption "temenos NixOS microVM precinct for omp";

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
        Whether `omp` starts in the sandbox, with `omp-host` for running it directly. Off on
        NixOS until the cloud-hypervisor guest has been booted on real hardware.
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
        home.packages = [
          temenosBin
          daemonBin
          nonoPkg
        ];

        programs.zsh.initContent = lib.mkIf config.my.zsh.enable (
          lib.mkOrder 560 ''
            source ${./zsh.zsh}
          ''
        );
      }
      (lib.mkIf host.isDarwin {
        launchd.agents = {
          temenos-daemon = {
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

          # Its path changes with the configuration, so each switch runs it once.
          temenos-prepare = {
            enable = true;
            config = {
              ProgramArguments = [ (lib.getExe prepareBin) ];
              EnvironmentVariables.HOME = config.hm.home.homeDirectory;
              LimitLoadToSessionType = "Aqua";
              RunAtLoad = true;
              StandardOutPath = "${config.hm.xdg.stateHome}/temenos-prepare.log";
              StandardErrorPath = "${config.hm.xdg.stateHome}/temenos-prepare.log";
            };
          };

          temenos-auth-broker = lib.mkIf (ompPkg != null) {
            enable = true;
            config = {
              ProgramArguments = [ (lib.getExe brokerBin) ];
              EnvironmentVariables.HOME = config.hm.home.homeDirectory;
              LimitLoadToSessionType = "Aqua";
              RunAtLoad = true;
              KeepAlive = true;
              ThrottleInterval = 15;
              StandardOutPath = "${config.hm.xdg.stateHome}/temenos-broker.log";
              StandardErrorPath = "${config.hm.xdg.stateHome}/temenos-broker.log";
            };
          };

          temenos-auth-gateway = lib.mkIf (ompPkg != null) {
            enable = true;
            config = {
              ProgramArguments = [ (lib.getExe gatewayBin) ];
              EnvironmentVariables.HOME = config.hm.home.homeDirectory;
              LimitLoadToSessionType = "Aqua";
              RunAtLoad = true;
              KeepAlive = true;
              ThrottleInterval = 15;
              StandardOutPath = "${config.hm.xdg.stateHome}/temenos-gateway.log";
              StandardErrorPath = "${config.hm.xdg.stateHome}/temenos-gateway.log";
            };
          };
        };
      })
      (lib.mkIf host.isNixos {
        systemd.user.services = {
          temenos-daemon = {
            Unit.Description = "Temenos host egress proxy and vsock control daemon";
            Service = {
              ExecStart = lib.getExe daemonBin;
              Restart = "always";
              RestartSec = 2;
            };
            Install.WantedBy = [ "default.target" ];
          };

          temenos-prepare = {
            Unit.Description = "Build the temenos guest image for this configuration";
            Service = {
              Type = "oneshot";
              ExecStart = lib.getExe prepareBin;
            };
            Install.WantedBy = [ "default.target" ];
          };

          temenos-auth-broker = lib.mkIf (ompPkg != null) {
            Unit.Description = "Host omp auth-broker behind the temenos LLM gateway";
            Service = {
              ExecStart = lib.getExe brokerBin;
              Restart = "always";
              RestartSec = 5;
            };
            Install.WantedBy = [ "default.target" ];
          };

          temenos-auth-gateway = lib.mkIf (ompPkg != null) {
            Unit = {
              Description = "Host omp auth-gateway making LLM calls for temenos microVMs";
              After = [ "temenos-auth-broker.service" ];
            };
            Service = {
              ExecStart = lib.getExe gatewayBin;
              Restart = "always";
              RestartSec = 5;
            };
            Install.WantedBy = [ "default.target" ];
          };
        };
      })
    ];
  };
}
