{
  host,
  lib,
  ...
}:
{
  imports = lib.optional host.isDarwin ./darwin.nix ++ lib.optional host.isNixos ./nixos.nix;

  options.my.gaming = {
    enable = lib.mkEnableOption "gaming launchers and runtime stack (Steam; plus Lutris/Proton/Gamescope/MangoHud on NixOS)";

    workspace = lib.mkOption {
      type = lib.types.nullOr (lib.types.either lib.types.ints.positive lib.types.str);
      default = 9;
      example = 9;
      description = "Hyprland workspace where NixOS gaming launchers and games open silently; set null to disable routing.";
    };
  };
}
