# Fleet identity, signing authorities, and SSH trust keys (single source of truth).
{
  host,
  lib,
  ...
}:
let
  githubKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKR+HVQzXvcBYVQfQw+OCY4dwalWIZKpu+n9mxn949we";
in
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
      default = githubKey;
      description = ''
        Default SSH public key (1Password GitHub signing key) passed to
        Git user.signingkey on signing hosts.
      '';
    };

    # The trust lists below default to empty and get the fleet keys as config,
    # so a host that adds a key extends the list instead of replacing it.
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
        Android phone (neos) SSH public keys added to the nix-config block
        of ~/.ssh/authorized_keys for Tern remote (UDP 8376) sessions only.
      '';
    };

    fleetSshKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Shared 1Password Fleet SSH public key(s) exposed only on controller
        hosts (hyperion, amarna) and authorized for OpenSSH TCP 22 and Tern
        remote UDP 8376 fleet-wide.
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
  };

  config.my.identity = {
    gitSigningKeys = [ githubKey ];

    phoneSigningKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGhXWCktQhqqE45khB0/hXWndhi/vAEnlqriadvVTeNe neos-termux"
    ];

    phoneTernKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN5zfeDNhvOjWlUjn6ApSmgwE13J8odpvIr2NZW0ZmnC tern@localhost"
    ];

    fleetSshKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAISmrhtig/S6hGOlHOs2EuFjUj6GfEgxgqdeYWg4H+9 fleet-ssh"
    ];

    yubikeySshKeys = [
      # Primary YubiKey 5C Nano (serial 35904923, resident user nix-config-primary)
      "verify-required sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAINwJ0eFuoHKO/aIpw486nocRP0VjtIzhhyylrErC99c5AAAABHNzaDo= yubikey-35904923"
      # Backup YubiKey 5C Nano (serial 27235456, resident user nix-config-backup)
      "verify-required sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIFOGvAq3Xug7ePqck6dXNo7mH9MBKyINmE9cAscrvNg8AAAABHNzaDo= yubikey-27235456"
    ];

    yubikeyU2fKeys = [
      # Primary YubiKey 5C Nano (serial 35904923)
      "Ab+3bEg2uIQCFmh9QN6VbHsEMVLH8mbCYXnqAH3AUTJOqLYjOsSNhnxcZtSKmf3cd218VXhmWTKb21X2rZznoA==,CN7sqJcktzCykniWtyaEZxHvgokZyiM2t8h8qd/qi0lAzfklCxYqK9KTh8mg+bhI5XlJSEWV8bVdWNgSmLnvnQ==,es256,+presence"
      # Backup YubiKey 5C Nano (serial 27235456)
      "g/r9/x7wOJ4z1EUQkTr9NQZdrwh63TfAEeAaZ64bGaBujFuNL3fVKAeNevr+leGK9RO6ZlO2ThRqpn/rd/bSpg==,7+uJBGdJuknEtBVb4yBtpbs44f23BqNGcp/bLwm+1WpsuywiftfM2WGxtJbjJc6uOnR/s7sJeedB782qQwp+Fw==,es256,+presence"
    ];
  };
}
