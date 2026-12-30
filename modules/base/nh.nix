{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.nh;
in
{
  options.my.nh = {
    enable = lib.mkEnableOption "nh Nix CLI helper with NH_FLAKE defaults";

    flake = lib.mkOption {
      type = lib.types.str;
      default = "${host.home}/src/nix-config";
      description = "Default flake directory exported via NH_FLAKE.";
    };
  };

  config = lib.mkIf cfg.enable {
    hm.home.packages = [ pkgs.attic-client ];

    programs.nh = {
      enable = true;
      inherit (cfg) flake;
    }
    // lib.optionalAttrs host.isNixos {
      clean = {
        enable = lib.mkDefault true;
        dates = lib.mkDefault "weekly";
        extraArgs = lib.mkDefault "--keep 5 --keep-since 14d";
      };
    };
  };
}
