{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.sudo;
  bullaAuthKey = config.my.identity.bullaAuthKey;
  hasRssh = cfg.enableRssh && bullaAuthKey != null;

  sudoAuthKeysFile = pkgs.writeText "sudo-authorized-keys" ''
    ${lib.optionalString (bullaAuthKey != null) bullaAuthKey}
  '';

  rsshLib = "${pkgs.pam_rssh}/lib/libpam_rssh${pkgs.stdenv.hostPlatform.extensions.sharedLibrary}";
  rsshLine = lib.optionalString hasRssh ''
    auth       sufficient     ${rsshLib} auth_key_file=/etc/nix-config/sudo-authorized-keys cue
  '';
in
{
  config = lib.mkIf cfg.enable {
    environment.etc = {
      "sudoers.d/10-nix-config-bulla" = {
        text =
          "Defaults timestamp_timeout=${toString cfg.timestampTimeout}\n"
          + lib.optionalString hasRssh ''
            Defaults env_keep += "SSH_AUTH_SOCK"
          '';
      };
    }
    // lib.optionalAttrs hasRssh {
      "nix-config/sudo-authorized-keys".source = sudoAuthKeysFile;
    };

    # macOS uses OpenPAM (no pam_exec.so or Linux bracket jump syntax).
    # Headless Macs (sigil) skip Touch ID entirely; workstations use
    # pam_reattach with ignore_ssh so SSH sessions skip GUI reattach while
    # pam_tid skips locked/non-GUI contexts automatically.
    security.pam.services.sudo_local =
      if cfg.headless then
        {
          enable = hasRssh;
          touchIdAuth = false;
          reattach = false;
          text = rsshLine;
        }
      else
        {
          enable = true;
          touchIdAuth = false;
          reattach = false;
          text = ''
            auth       optional       ${pkgs.pam-reattach}/lib/pam/pam_reattach.so ignore_ssh
            auth       sufficient     pam_tid.so
            ${rsshLine}
          '';
        };
  };
}
