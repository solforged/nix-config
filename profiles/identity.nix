# Fleet identity, signing authorities, and SSH trust keys (single source of truth).
# Key lists start empty until the fresh key rollover; every consumer evaluates
# cleanly when empty and fails closed at runtime.
{
  host,
  lib,
  ...
}:
{
  options.my.identity = {
    user = lib.mkOption {
      type = lib.types.str;
      default = host.user;
      description = "Primary user account name on this host.";
    };

    gitName = lib.mkOption {
      type = lib.types.str;
      default = "solforged";
      description = "Default Git commit author name.";
    };

    gitEmail = lib.mkOption {
      type = lib.types.str;
      default = "sol@sowilo.io";
      description = "Default Git commit author email.";
    };

    githubSigningKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Default SSH public key (1Password GitHub signing key) passed to
        Git user.signingkey on signing hosts.
      '';
    };

    gitSigningKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Workstation SSH public keys trusted for Git commit signatures and
        automatic signed pulls (1Password GitHub signing keys).
      '';
    };

    phoneSigningKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Android Termux (neos) SSH public keys trusted to sign Git commits
        and authorize pushes to main (never authorized for OpenSSH TCP 22).
      '';
    };

    phoneTernKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Android phone (neos) SSH public keys added to writable
        ~/.ssh/authorized_keys for Tern remote (UDP 8376) sessions only.
      '';
    };

    fleetSshKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Shared 1Password Fleet SSH public key(s) exposed only on controller
        hosts (hyperion, amarna) and authorized for OpenSSH TCP 22 fleet-wide.
      '';
    };

    yubikeySshKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Break-glass YubiKey FIDO2 SSH public keys authorized on all hosts (rolled at v1.0).";
    };

    yubikeyU2fKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "<KeyHandle>,<UserKey>,es256,+presence" ];
      description = ''
        YubiKey FIDO2 registrations for NixOS pam_u2f (sudo and polkit),
        generated with `pamu2fcfg -n -o pam://nix-config -i pam://nix-config`
        without the leading colon (rolled at v1.0).
      '';
    };
  };
}
