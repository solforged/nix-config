# Fleet identity, signing authorities, and SSH peer keys (single source of truth).
# Key lists start empty in M1 and are populated during the M2/M6 fresh key rollover.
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

    gitSigningKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        SSH public keys authorized for Git commit signatures (1Password
        workstation signing keys plus the Android Termux `neos` key). Populated
        during the fresh key rollover in M2/M6.
      '';
    };

    yubikeySshKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Break-glass YubiKey FIDO2 SSH public keys authorized on all hosts.";
    };

    yubikeyU2fKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "<KeyHandle>,<UserKey>,es256,+presence" ];
      description = ''
        YubiKey FIDO2 registrations for NixOS pam_u2f (sudo and polkit),
        generated with `pamu2fcfg -n -o pam://nix-config -i pam://nix-config`
        without the leading colon.
      '';
    };

    peerSshKeys = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        hyperion = "ssh-ed25519 AAAA... hyperion";
      };
      description = ''
        Per-workstation SSH public keys keyed by host name. Hosts authorize all
        peer keys except their own plus yubikeySshKeys.
      '';
    };
  };
}
