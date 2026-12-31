{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  manual = inputs.self.packages.${host.system}.fleet-manual;
  docs = "${manual}/share/doc/nix-config";

  reader = pkgs.writeShellApplication {
    name = "fleet-doc";
    runtimeInputs = [ pkgs.moor ];
    text = ''
      topic=''${1:-fleet}
      case "$topic" in
        fleet|reading|bootstrap|signing|secure-boot|darwin|nixos) exec moor -wrap "${docs}/$topic.md" ;;
        *) echo 'Usage: fleet-doc [fleet|reading|bootstrap|signing|secure-boot|darwin|nixos]' >&2; exit 64 ;;
      esac
    '';
  };

  search = pkgs.writeShellApplication {
    name = "ns";
    runtimeInputs = [
      pkgs.nix-search-tv
      pkgs.fzf
    ];
    text = ''
      indexes=()
      if [[ ''${1:-} == --fleet ]]; then
        indexes=(--indexes fleet-darwin --indexes fleet-nixos)
        shift
      fi
      nix-search-tv print "''${indexes[@]}" | fzf --query "$*" --scheme history \
        --preview 'nix-search-tv preview {}' --preview-window wrap
    '';
  };

  # `nix develop` (2.35.6+1) never removes its TMPDIR
  # (nix-develop-<pid>-<rand>), even on clean exit — one empty dir per
  # invocation, hundreds a day. Reap dirs untouched for 24h that are empty,
  # the same rule ducktape's tmp-leak-reaper uses; a live shell's TMPDIR is
  # non-empty or fresh, so neither is touched.
  reapNixDevelop = pkgs.writeShellApplication {
    name = "nix-develop-reap";
    runtimeInputs = [ pkgs.findutils ];
    text = ''
      find /tmp -mindepth 1 -maxdepth 1 -ignore_readdir_race \
        -type d -name 'nix-develop-*' -mmin +1440 -empty -delete
    '';
  };
in
{
  options.my.cli.fleetDocs = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Whether to install this fleet's own options and guides for offline search.";
  };

  config.hm = lib.mkIf config.my.cli.enable (
    lib.mkMerge [
      {
        home.packages = [
          pkgs.nix-inspect
          search
        ]
        ++ lib.optional config.my.cli.fleetDocs reader;

        programs.nix-search-tv = {
          enable = true;
          settings = {
            indexes = [
              "nixpkgs"
              "nixos"
              "darwin"
              "home-manager"
              "noogle"
            ];
            # File indexes join the search automatically. Store paths let the
            # indexer notice a new manual without waiting for a network refresh.
            experimental.options_file = lib.mkIf config.my.cli.fleetDocs {
              fleet-darwin = "${docs}/darwin.json";
              fleet-nixos = "${docs}/nixos.json";
            };
          };
        };
      }

      (lib.mkIf host.isNixos {
        systemd.user.services.nix-develop-reap = {
          Unit.Description = "Reap empty nix-develop-* directories leaked by nix develop";
          Service = {
            Type = "oneshot";
            ExecStart = lib.getExe reapNixDevelop;
          };
        };
        systemd.user.timers.nix-develop-reap = {
          Unit.Description = "Hourly reap of leaked nix-develop-* directories";
          Timer = {
            OnBootSec = "5min";
            OnUnitActiveSec = "1h";
            Persistent = true;
            Unit = "nix-develop-reap.service";
          };
          Install.WantedBy = [ "timers.target" ];
        };
      })

      (lib.mkIf host.isDarwin {
        launchd.agents.nix-develop-reap = {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe reapNixDevelop) ];
            StartInterval = 3600;
            StandardOutPath = "${config.hm.xdg.stateHome}/nix-develop-reap.log";
            StandardErrorPath = "${config.hm.xdg.stateHome}/nix-develop-reap.log";
          };
        };
      })
    ]
  );
}
