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
in
{
  config.hm = lib.mkIf config.my.cli.enable {
    home.packages = [
      pkgs.nix-inspect
      reader
      search
    ];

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
        experimental.options_file = {
          fleet-darwin = "${docs}/darwin.json";
          fleet-nixos = "${docs}/nixos.json";
        };
      };
    };
  };
}
