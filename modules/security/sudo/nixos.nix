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
  hasU2f = u2fKeys != [ ] && !cfg.headless;
  bullaAuthKey = config.my.identity.bullaAuthKey;
  hasRssh = cfg.enableRssh && bullaAuthKey != null;

  pamIsRemote = pkgs.writeShellApplication {
    name = "nix-config-pam-is-remote";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.procps
    ];
    text = builtins.readFile ./pam-is-remote.sh;
  };

  sudoAuthKeysFile = pkgs.writeText "sudo-authorized-keys" ''
    ${lib.optionalString (bullaAuthKey != null) bullaAuthKey}
  '';

  mkRemoteGate = service: {
    skip-u2f-if-remote = {
      order = service.rules.auth.u2f.order - 10;
      control = "[success=1 default=ignore]";
      modulePath = "${pkgs.pam}/lib/security/pam_exec.so";
      args = [
        "quiet"
        (lib.getExe pamIsRemote)
      ];
    };
  };
in
{
  config = lib.mkIf cfg.enable {
    # Root-owned key file accepted by pam_rssh: contains ONLY Bulla's
    # canonical-auth key (never unattended hardware keys).
    environment.etc."nix-config/sudo-authorized-keys" = lib.mkIf hasRssh {
      mode = "0644";
      source = sudoAuthKeysFile;
    };

    # Memory-safe sudo executable by wheel only.
    security.sudo-rs = {
      enable = true;
      execWheelOnly = true;
      wheelNeedsPassword = lib.mkDefault true;
      extraConfig =
        "Defaults passwd_tries=3\n"
        + "Defaults timestamp_timeout=${toString cfg.timestampTimeout}\n"
        + lib.optionalString hasRssh ''
          Defaults env_keep += "SSH_AUTH_SOCK"
        '';
    };

    security.pam = {
      u2f = lib.mkIf hasU2f {
        settings = {
          origin = "pam://nix-config";
          appid = "pam://nix-config";
          # Store-backed and root-owned so user processes cannot register extra keys.
          authfile = pkgs.writeText "u2f-mappings" (
            lib.concatStringsSep ":" ([ host.user ] ++ u2fKeys) + "\n"
          );
          cue = true;
        };
      };

      rssh = lib.mkIf hasRssh {
        enable = true;
        settings = {
          auth_key_file = "/etc/nix-config/sudo-authorized-keys";
          cue = true;
        };
      };

      services = {
        sudo = {
          u2f.enable = hasU2f;
          rssh = hasRssh;
          rules.auth =
            lib.optionalAttrs hasU2f (mkRemoteGate config.security.pam.services.sudo)
            // lib.optionalAttrs (hasU2f && hasRssh) {
              # Ensure local unlocked console tries YubiKey first, while remote/Tern/locked
              # sessions skip u2f and hit pam_rssh (Bulla passkey) immediately.
              rssh.order = lib.mkForce (config.security.pam.services.sudo.rules.auth.u2f.order + 10);
            };
        };

        # sudo-rs authenticates `sudo -i` under its own PAM service.
        sudo-i = {
          u2f.enable = hasU2f;
          rssh = hasRssh;
          rules.auth =
            lib.optionalAttrs hasU2f (mkRemoteGate config.security.pam.services.sudo-i)
            // lib.optionalAttrs (hasU2f && hasRssh) {
              rssh.order = lib.mkForce (config.security.pam.services.sudo-i.rules.auth.u2f.order + 10);
            };
        };

        polkit-1.u2f.enable = hasU2f;
      };
    };
  };
}
