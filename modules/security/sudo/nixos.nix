{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.sudo;
  u2fKeys = config.my.identity.yubikeyU2fKeys;
  hasU2f = u2fKeys != [ ];
in
{
  config = lib.mkIf cfg.enable {
    # Memory-safe sudo executable by wheel only.
    security.sudo-rs = {
      enable = true;
      execWheelOnly = true;
      wheelNeedsPassword = lib.mkDefault true;
      # With a hardware key, authorizing is a touch, so skip credential caching.
      extraConfig =
        "Defaults passwd_tries=3\n" + lib.optionalString hasU2f "Defaults timestamp_timeout=0\n";
    };

    # Touch-to-authorize for privilege escalation when YubiKey U2F registrations
    # exist; over SSH with no key attached, sudo falls back to the password.
    security.pam = lib.mkIf hasU2f {
      u2f.settings = {
        origin = "pam://nix-config";
        appid = "pam://nix-config";
        # Store-backed and root-owned so user processes cannot register extra keys.
        authfile = pkgs.writeText "u2f-mappings" (
          lib.concatStringsSep ":" ([ host.user ] ++ u2fKeys) + "\n"
        );
        cue = true;
      };
      services = {
        sudo.u2f.enable = true;
        # sudo-rs authenticates `sudo -i` under its own PAM service.
        sudo-i.u2f.enable = true;
        polkit-1.u2f.enable = true;
      };
    };
  };
}
