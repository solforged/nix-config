{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai.ovnfs;

  fleetOvnfsNewBin = pkgs.writeShellApplication {
    name = "fleet-ovnfs-new";
    runtimeInputs = [ pkgs.nodejs ] ++ lib.optional (cfg.package != null) cfg.package;
    text = ''
      exec node ${./fleet-ovnfs-new.mjs} "$@"
    '';
  };
in
{
  options.my.ai.ovnfs = {
    enable = lib.mkEnableOption "ovnfs copy-on-write checkouts and safe agent checkout wrapper";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = pkgs.nix-config-ovnfs or null;
      defaultText = lib.literalExpression "pkgs.nix-config-ovnfs or null";
      description = ''
        ovnfs package to install, or null to use an ovnfs binary installed
        elsewhere (for example, managed by Tern).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    hm.home.packages = [ fleetOvnfsNewBin ] ++ lib.optional (cfg.package != null) cfg.package;
  };
}
