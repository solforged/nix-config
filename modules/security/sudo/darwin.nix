{
  config,
  lib,
  ...
}:
let
  cfg = config.my.sudo;
in
{
  config = lib.mkIf cfg.enable {
    security.pam.services.sudo_local = {
      touchIdAuth = true;
      reattach = true;
    };
  };
}
