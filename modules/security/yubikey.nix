{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.yubikey;
in
{
  options.my.yubikey = {
    enable = lib.mkEnableOption "YubiKey CLI and PIV age plugin tooling";
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home-manager.users.${host.user}.home.packages = [
          pkgs.age-plugin-yubikey
          pkgs.yubikey-manager
        ];
      }
      (lib.optionalAttrs host.isNixos {
        services.pcscd.enable = true;
      })
    ]
  );
}
