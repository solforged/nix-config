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
        Legacy default SSH public key (1Password GitHub signing key) used on
        signing hosts before Bulla cutover.
      '';
    };

    bullaGitSignKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Canonical Bulla Git commit/tag signing Ed25519 public key (TPM2-sealed
        on nineveh, gated by WebAuthn passkeys). Populated during Bulla init.
      '';
    };

    bullaAuthKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Canonical Bulla SSH auth / pam_rssh Ed25519 public key (domain-separated
        from bullaGitSignKey). Authorized for remote sudo and sigil GitHub auth,
        never for OpenSSH TCP 22 fleet login.
      '';
    };

    # The trust lists below default to empty and get the fleet keys as config,
    # so a host that adds a key extends the list instead of replacing it.
    gitSigningKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Primary SSH public keys trusted for Git commit signatures and automatic
        signed pulls.
      '';
    };

    phoneSigningKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Backup signing keys (Android Termux neos and optional sigil fallback)
        trusted for Git commits when nineveh is offline (never TCP 22 OpenSSH).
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

    leafTernKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Leaf workstation hardware SSH public keys (e.g., aster Secure Enclave)
        authorized for Tern remote (UDP 8376) only, never OpenSSH TCP 22.
      '';
    };

    fleetControllerKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Per-controller unattended hardware SSH public keys (amarna TPM2 via
        ssh-tpm-agent and hyperion Secure Enclave via bulla-se-agent),
        authorized for OpenSSH TCP 22 and Tern remote UDP 8376 fleet-wide.
      '';
    };

    fleetSshKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Legacy shared 1Password Fleet SSH public key(s), kept during cutover
        and emptied once fleetControllerKeys are provisioned.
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
        YubiKey FIDO2 registrations for NixOS pam_u2f (local unlocked sudo and
        polkit), generated with `pamu2fcfg -n -o pam://nix-config -i pam://nix-config`
        without the leading colon.
      '';
    };

    yubikeyAgeRecipients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "YubiKey PIV Slot 82 age recovery recipients (age-plugin-yubikey).";
    };

    fleetAgeRecipients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Per-host hardware age recipients (age-plugin-se on macOS, age-plugin-tpm
        on NixOS) used alongside yubikeyAgeRecipients for multi-recipient fnox
        fleet secrets when my.fnox.useAgeFleetProvider is on.
      '';
    };
  };

  config.my.identity = {
    bullaGitSignKey = lib.mkDefault "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICQz6YJ3igG3/WczLENjMEr1kud56OH5xju6f+9PCtTj bulla-git-sign";
    bullaAuthKey = lib.mkDefault "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK9XC61FKd7HWPKmj72+gngCQtfanSZaCqnAtL3Ji/jv bulla-auth";

    gitSigningKeys = [ githubKey ];

    phoneSigningKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGhXWCktQhqqE45khB0/hXWndhi/vAEnlqriadvVTeNe neos-termux"
    ];

    phoneTernKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN5zfeDNhvOjWlUjn6ApSmgwE13J8odpvIr2NZW0ZmnC tern@localhost"
    ];

    leafTernKeys = [
      # aster (Apple Silicon Secure Enclave, Tern remote UDP 8376 only)
      "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBFVEDHY8gGp+UjhnmNkqQaRuTVg5COHpN9SOnnib3qz6eXg2DP3NqgLZ84taWaqIFpHgFDMPHZWE1KVSflEtApk= aster-se"
    ];

    fleetControllerKeys = [
      # amarna (AMD fTPM via ssh-tpm-agent)
      "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBLcq/5whC4d8lr31oDemncAt3vmphFNTlfPmcccaYXsYSbvEojEw2OmVzKlXacJVSA1QXlXzAPNSBt2t9Ti1vtU= amarna-tpm"
      # hyperion (Apple Silicon Secure Enclave via bulla-se-agent)
      "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBIzxivNdFeZMjB4kvDF41U37XarLIOi9MXejGrI0UmTkdZrcenvZWh8Qy/Ru7I+a8Fw6dkn1Pw4vW5r48Vdwad0= hyperion-se"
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

    yubikeyAgeRecipients = [
      # Primary YubiKey 5C Nano (serial 35904923, PIV Slot 82)
      "age1tag1q2xxhz6gm9v3jvk2k4ud94fpa9p0l6rvg6fushf0zcpdcpdmdzgf5a3p3uw"
      # Backup YubiKey 5C Nano (serial 27235456, PIV Slot 82)
      "age1tag1qvjk8kdulzd5kxq7sxc2f85zw7lgkfa2v68suxrsfx5k7rpfzc0ry9fudtt"
    ];

    fleetAgeRecipients = [
      # amarna (AMD fTPM via age-plugin-tpm)
      "age1tag1q204ser8ndwul9mqjqfldrptnhwkemjy4zmudu3xdxcmkaghzwefy982sue"
      # hyperion (Apple Silicon Secure Enclave via age-plugin-se)
      "age1se1q0m9ed853lzq6fzrdt2n9dlu2lf55lp4kjwgawwsf7sq0ut4dkn2278srwp"
      # aster (Apple Silicon Secure Enclave via age-plugin-se)
      "age1se1qfyp22jylj6cpkevsdwcavz42hall9ajfp9ldj28devmhf08wwssyrajanz"
      # sigil (Apple Silicon Secure Enclave via age-plugin-se)
      "age1se1qg22vsmje0kxw4v3p77ys5lzy2s3zlfy9kjk0dxeprx5s4qgtfc9g4s4u38"
      # nineveh (AMD fTPM via age-plugin-tpm)
      "age1tag1qf7t2jry7uwh3pjvp97ex86jjasgkpmrjlf7nmlandpxazsvwenn79jh4th"
    ];
  };
}
