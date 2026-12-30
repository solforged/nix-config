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
  hasFprint = config.services.fprintd.enable && !cfg.headless;
  hasU2f = u2fKeys != [ ] && !cfg.headless;
  localAuthCount = (if hasFprint then 1 else 0) + (if hasU2f then 1 else 0);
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

  fprintSettings = {
    max-tries = 3;
    timeout = 10;
  };

  mkLocalAuthRules =
    service:
    let
      u2fOrder = service.rules.auth.u2f.order;
      fprintOrder = if hasU2f then u2fOrder - 10 else service.rules.auth.fprintd.order;
      firstLocalOrder = if hasFprint then fprintOrder else u2fOrder;
      lastLocalOrder = if hasU2f then u2fOrder else fprintOrder;
    in
    lib.optionalAttrs hasFprint {
      fprintd = {
        order = lib.mkIf hasU2f (lib.mkForce fprintOrder);
        settings = fprintSettings;
      };
    }
    // lib.optionalAttrs (localAuthCount > 0) {
      skip-local-if-remote = {
        order = firstLocalOrder - 10;
        control = "[success=${toString localAuthCount} default=ignore]";
        modulePath = "${pkgs.pam}/lib/security/pam_exec.so";
        args = [
          "quiet"
          (lib.getExe pamIsRemote)
        ];
      };
    }
    // lib.optionalAttrs (localAuthCount > 0 && hasRssh) {
      # Local unlocked sessions try fingerprint then YubiKey; remote/Tern/locked
      # sessions skip local hardware and hit pam_rssh (Bulla passkey) immediately.
      rssh.order = lib.mkForce (lastLocalOrder + 10);
    };
in
{
  # NixOS defaults fprintAuth = services.fprintd.enable on every PAM service,
  # which breaks gnome-keyring unlock at greetd/login and stalls remote sudo
  # or sshd on a desk reader. Require explicit per-service opt-in instead.
  options.security.pam.services = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        fprintAuth = lib.mkDefault false;
      }
    );
  };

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
          cue_prompt = "Approve sudo on neos (Bulla).";
        };
      };

      services = {
        sudo = {
          fprintAuth = hasFprint;
          u2f.enable = hasU2f;
          rssh = hasRssh;
          rules.auth = mkLocalAuthRules config.security.pam.services.sudo;
        };

        # sudo-rs authenticates `sudo -i` under its own PAM service.
        sudo-i = {
          fprintAuth = hasFprint;
          u2f.enable = hasU2f;
          rssh = hasRssh;
          rules.auth = mkLocalAuthRules config.security.pam.services.sudo-i;
        };

        polkit-1 = {
          fprintAuth = hasFprint;
          u2f.enable = hasU2f;
          rules.auth = lib.optionalAttrs hasFprint {
            fprintd = {
              order = lib.mkIf hasU2f (
                lib.mkForce (config.security.pam.services.polkit-1.rules.auth.u2f.order - 10)
              );
              settings = fprintSettings;
            };
          };
        };
      };
    };
  };
}
