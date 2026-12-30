{
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  hmLib = inputs.home-manager.lib.hm;
in
{
  # `hm.<option>` is `home-manager.users.<primary user>.<option>`: modules
  # write `hm.programs.git = …` and read `config.hm.xdg.configHome`.
  imports = [ (lib.mkAliasOptionModule [ "hm" ] [ "home-manager" "users" host.user ]) ];

  # Home Manager helpers as module arguments, so modules take `hmLib` or
  # `mkMutableConfig` instead of importing them by relative path.
  _module.args = {
    inherit hmLib;
    mkMutableConfig = import ../../lib/mkMutableConfig.nix { inherit hmLib lib pkgs; };
  };

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "nix-config-backup";
    extraSpecialArgs = {
      inherit host inputs;
    };
  };
}
