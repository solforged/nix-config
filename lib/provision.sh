# shellcheck shell=bash
# Reinstall a disko-managed NixOS host with LUKS2, Secure Boot, and TPM2
# unlock. See docs/secure-boot.md. FLAKE (this flake's source) is set by
# the Nix wrapper.

: "${FLAKE:?FLAKE must be set by the provision wrapper}"
export NIX_CONFIG="extra-experimental-features = nix-command flakes"

usage() {
    cat <<'EOF'
Usage:
  provision backup <dir>                         On the old system: archive home and service state to <dir>.
  provision install <dir> [host]                 From the NixOS ISO, as root: erase, encrypt, restore, install.
  provision install --fresh [--stage <dir>] [host]
                                                 From the NixOS ISO, as root: fresh install with no backup archive.
  provision enroll [host]                        From the NixOS ISO, as root: redo the end of an install (login
                                                 password, YubiKeys, recovery key) on the installed disk.
  provision finish [host]                        On the new system, once Secure Boot enforces: bind the TPM.

<dir> is a mounted USB drive (ext4 or exFAT) or staging directory outside /mnt.
[host] defaults to amarna for install/enroll and the current hostname for finish.
EOF
}

die() {
    printf 'provision: %s\n' "$*" >&2
    exit 1
}

# Data byte of an EFI global variable (the first four bytes are attributes).
efi_var() {
    local f="/sys/firmware/efi/efivars/$1-8be4df61-93ca-11d2-aa0d-00e098032b8c"
    [ -e "$f" ] && od -An -tu1 -j4 -N1 "$f" | tr -d ' '
}

pcr15_zero=0000000000000000000000000000000000000000000000000000000000000000

# Derive the target block disk, LUKS partition path, and passwordFile from the
# host's disko configuration so no host or partition names are hardcoded.
resolve_disko_luks() {
    local host=$1
    nix eval --json "$FLAKE#nixosConfigurations.$host.config.disko.devices.disk" \
        --apply 'disks:
            let
              matches = builtins.concatLists (
                builtins.attrValues (
                  builtins.mapAttrs (
                    _: d:
                    let
                      parts = builtins.attrValues (d.content.partitions or { });
                      luksParts = builtins.filter (p: (p.content.type or null) == "luks") parts;
                    in
                    map (p: {
                      disk = d.device;
                      luksDev = p.device;
                      passwordFile = p.content.passwordFile or "/tmp/luks-passphrase";
                    }) luksParts
                  ) disks
                )
              );
            in
            if builtins.length matches == 1 then
              builtins.head matches
            else
              throw ("expected exactly one disko LUKS partition, found " + toString (builtins.length matches))'
}

# Pull configured substituters and trusted public keys for the target host so
# nixos-install uses binary caches (such as cache.numtide.com) on first install.
resolve_host_nix_config() {
    local host=$1 cache_cfg
    cache_cfg=$(nix eval --raw "$FLAKE#nixosConfigurations.$host.config.nix.settings" \
        --apply 's:
            let
              asList = v: if v == null then [] else if builtins.isList v then v else [ v ];
              subs = asList (s.substituters or null) ++ asList (s.extra-substituters or null);
              keys = asList (s.trusted-public-keys or null) ++ asList (s.extra-trusted-public-keys or null);
            in
            (if subs != [] then
              "extra-substituters = " + builtins.concatStringsSep " " subs + "\n"
            else "") +
            (if keys != [] then
              "extra-trusted-public-keys = " + builtins.concatStringsSep " " keys
            else "")')
    if [ -n "$cache_cfg" ]; then
        printf 'extra-experimental-features = nix-command flakes\n%s\n' "$cache_cfg"
    else
        printf 'extra-experimental-features = nix-command flakes\n'
    fi
}

# Write disko's passwordFile on the installer's tmpfs and shred it on exit.
keyfile=""
cleanup_keyfile() {
    if [ -n "$keyfile" ]; then
        shred -u "$keyfile" 2>/dev/null || true
    fi
}

write_keyfile() {
    keyfile=$1
    trap cleanup_keyfile EXIT
    (umask 077 && printf '%s' "$2" >"$keyfile")
}

# Resolve the expected offline Tern tarball filename if the target host installs
# pkgs.nix-config-tern (pkgs.requireFile), or return an empty string otherwise.
resolve_required_tern() {
    local host=$1
    nix eval --raw "$FLAKE#nixosConfigurations.$host.config.my.tern" \
        --apply 't:
            if (t.enable or false) && (t.package or null) != null then
              t.package.src.name or ""
            else
              ""'
}

# Pre-stage invite-only Linux Tern tarballs into /mnt/nix/store so nixos-install
# satisfies pkgs.nix-config-tern (pkgs.requireFile) offline.
stage_tern_tarballs() {
    local dir=$1 user=$2 staged=0 tarball
    local candidates=()
    shopt -s nullglob
    if [ -n "$dir" ]; then
        candidates+=("$dir"/Tern-*-linux-x86_64.tar.gz)
    fi
    candidates+=("/mnt/home/$user/.local/share/nix-config/archives"/Tern-*-linux-x86_64.tar.gz)
    shopt -u nullglob
    for tarball in "${candidates[@]}"; do
        echo "Pre-staging $tarball into /mnt/nix/store"
        nix-store --add-fixed sha256 --store /mnt "$tarball" >/dev/null
        staged=1
    done
    if [ "$staged" -eq 0 ]; then
        echo "Note: no Tern-*-linux-x86_64.tar.gz found in staged or restored archives."
    fi
}

# The end of an install, on the system mounted at /mnt: disk unlock methods
# first (they need $keyfile), then users and the login password. Safe to
# rerun: the first YubiKey and the recovery key replace earlier ones.
configure_target() {
    local host=$1 user=$2 luks_dev=$3 reply cmd vars
    local wipe=(--wipe-slot=fido2)
    while read -rp "Enroll a YubiKey for disk unlock? Insert it and press Enter, or type n: " reply &&
        [ "$reply" != n ]; do
        if systemd-cryptenroll --unlock-key-file="$keyfile" --fido2-device=auto "${wipe[@]}" "$luks_dev"; then
            wipe=()
        else
            echo "Not enrolled; try again."
        fi
    done
    echo "Recovery key: store it offline or in 1Password."
    systemd-cryptenroll --unlock-key-file="$keyfile" --recovery-key --wipe-slot=recovery "$luks_dev"
    read -rp "Press Enter once the recovery key is recorded."

    # userborn creates users from a unit at boot, and nixos-enter runs no
    # units, so run it once here; otherwise passwd finds no users at all.
    local cfg="$FLAKE#nixosConfigurations.$host.config"
    if [ "$(nix eval "$cfg.services.userborn.enable")" = true ]; then
        read -ra cmd <<<"$(nix eval --raw "$cfg.systemd.services.userborn.serviceConfig.ExecStart")"
        # The unit's PATH would hide the installer's own tools from nixos-enter.
        mapfile -t vars < <(nix eval --json "$cfg.systemd.services.userborn.environment" |
            jq -r 'to_entries[] | select(.key != "PATH") | "\(.key)=\(.value)"')
        mkdir -p /mnt/var/lib/userborn
        env "${vars[@]}" nixos-enter --root /mnt -- "${cmd[@]}"
    fi
    echo "Set the login password for $user:"
    until nixos-enter --root /mnt -c "passwd $user"; do echo "Try again."; done

    local finish_flake="github:solforged/nix-config"
    if [ -d "/mnt/home/$user/src/nix-config" ]; then
        # Printed literally as a command to run after logging in as $user.
        # shellcheck disable=SC2088
        finish_flake='~/src/nix-config'
    fi

    cat <<EOF

Installed. Remove the USB drive and reboot. Then:
  1. Unlock with the passphrase or a YubiKey. On this first boot the system
     creates its Secure Boot keys and reboots by itself; systemd-boot then
     enrolls them, and the firmware may reboot once more.
  2. Log in and run: nix run $finish_flake#provision -- finish
EOF
}

cmd_backup() {
    local dir=$1 user archive cred
    user=$(id -un)
    archive="$dir/$(uname -n)-backup.tar.zst"
    [ -d "$dir" ] || die "$dir is not a directory; mount the USB drive first"
    # Compare devices without btrfs's [/subvolume] suffix.
    local src home_src
    src=$(findmnt -no SOURCE --target "$dir")
    home_src=$(findmnt -no SOURCE --target "/home/$user")
    [ "${src%%[*}" != "${home_src%%[*}" ] || die "$dir is on the disk being replaced"
    case "$(findmnt -no FSTYPE --target "$dir")" in
        vfat) die "$dir is FAT32, which caps files at 4 GiB; use ext4 or exFAT" ;;
    esac
    local paths=("home/$user")
    if [ -d /var/lib/tailscale ]; then
        paths+=(var/lib/tailscale)
    fi
    shopt -s nullglob
    for cred in /etc/nix-config/*-smb.cred; do
        paths+=("${cred#/}")
    done
    shopt -u nullglob
    echo "Archiving ${paths[*]} to $archive"
    # Caches, Steam, and container images are re-downloadable.
    sudo tar --numeric-owner --acls --xattrs -C / -cpf - \
        --exclude="home/$user/.cache" \
        --exclude="home/$user/.local/share/Steam" \
        --exclude="home/$user/.local/share/containers" \
        --exclude="home/$user/.local/share/Trash" \
        "${paths[@]}" | zstd -T0 -3 >"$archive"
    sync
    ls -lh "$archive"
}

cmd_install() {
    local fresh=0 stage_dir="" dir="" host="amarna" archive="" required_tern=""
    local luks_info disk luks_dev password_file user
    local fna ses reply pass1 pass2 install_nix_config
    local positional=()

    while [ $# -gt 0 ]; do
        case "$1" in
            --fresh)
                fresh=1
                shift
                ;;
            --stage)
                [ $# -ge 2 ] || bad_usage
                stage_dir=$2
                shift 2
                ;;
            --stage=*)
                stage_dir=${1#--stage=}
                shift
                ;;
            -*)
                bad_usage
                ;;
            *)
                positional+=("$1")
                shift
                ;;
        esac
    done

    if [ "$fresh" -eq 1 ]; then
        [ "${#positional[@]}" -le 1 ] || bad_usage
        if [ "${#positional[@]}" -eq 1 ]; then
            host=${positional[0]}
        fi
    else
        [ -z "$stage_dir" ] || bad_usage
        [ "${#positional[@]}" -ge 1 ] && [ "${#positional[@]}" -le 2 ] || bad_usage
        dir=${positional[0]}
        stage_dir=$dir
        if [ "${#positional[@]}" -eq 2 ]; then
            host=${positional[1]}
        fi
    fi

    [ "$(id -u)" -eq 0 ] || die "run as root from the NixOS installer"
    if [ "$fresh" -eq 0 ]; then
        archive="$dir/$host-backup.tar.zst"
        [ -f "$archive" ] || die "no $archive (run 'provision backup' on the old system, or pass --fresh)"
        case "$(realpath "$dir")" in /mnt | /mnt/*) die "mount the backup outside /mnt, which disko uses" ;; esac
    elif [ -n "$stage_dir" ]; then
        [ -d "$stage_dir" ] || die "staging directory $stage_dir does not exist"
        case "$(realpath "$stage_dir")" in /mnt | /mnt/*) die "place staged files outside /mnt, which disko uses" ;; esac
    fi

    # Every check runs before anything is erased.
    [ "$(efi_var SetupMode)" = 1 ] ||
        die "firmware is not in setup mode: in Secure Boot > Key Management, delete the PK"
    local dbx=(/sys/firmware/efi/efivars/dbx-*)
    [ -e "${dbx[0]}" ] ||
        die "the firmware's dbx is empty: Restore Factory Keys, then delete only the PK"
    [ -e /dev/tpmrm0 ] || die "no TPM2 device"
    luks_info=$(resolve_disko_luks "$host")
    disk=$(jq -r .disk <<<"$luks_info")
    luks_dev=$(jq -r .luksDev <<<"$luks_info")
    password_file=$(jq -r .passwordFile <<<"$luks_info")
    user=$(nix eval --raw "$FLAKE#nixosConfigurations.$host.config.my.identity.user")
    [ -b "$disk" ] || die "$disk does not exist"

    if [ "$fresh" -eq 1 ]; then
        required_tern=$(resolve_required_tern "$host")
        if [ -n "$required_tern" ] && { [ -z "$stage_dir" ] || [ ! -f "$stage_dir/$required_tern" ]; }; then
            die "missing $required_tern: pass --stage <dir> containing $required_tern before erasing $disk"
        fi
    fi

    lsblk -o NAME,SIZE,MODEL "$disk"
    read -rp "Erase $disk and install $host? Type the host name to continue: " reply
    [ "$reply" = "$host" ] || die "aborted"

    read -rsp "LUKS passphrase (the fallback for every other unlock): " pass1
    echo
    read -rsp "Again: " pass2
    echo
    if [ -z "$pass1" ] || [ "$pass1" != "$pass2" ]; then
        die "passphrases are empty or differ"
    fi
    write_keyfile "$password_file" "$pass1"
    unset pass1 pass2

    # Cryptographic erase discards the drive's media key, so remapped flash
    # cannot keep old plaintext; fall back to a user-data erase.
    fna=$(nvme id-ctrl "$disk" -o json | jq .fna)
    ses=$((fna & 4 ? 2 : 1))
    echo "Erasing $disk (secure erase setting $ses)"
    nvme format "$disk" --ses="$ses" --force

    disko --mode destroy,format,mount --yes-wipe-all-disks --flake "$FLAKE#$host"

    if [ "$fresh" -eq 0 ]; then
        echo "Restoring $archive"
        zstd -dc "$archive" | tar --numeric-owner --acls --xattrs -xpf - -C /mnt
    fi

    stage_tern_tarballs "$stage_dir" "$user"
    install_nix_config=$(resolve_host_nix_config "$host")

    # Unsigned on this boot; Lanzaboote generates and enrolls keys on the next.
    NIX_CONFIG="$install_nix_config" nixos-install --flake "$FLAKE#$host" --no-root-passwd --no-channel-copy
    configure_target "$host" "$user" "$luks_dev"
}

cmd_enroll() {
    local host=$1 luks_info luks_dev password_file user pass
    [ "$(id -u)" -eq 0 ] || die "run as root from the NixOS installer"
    luks_info=$(resolve_disko_luks "$host")
    luks_dev=$(jq -r .luksDev <<<"$luks_info")
    password_file=$(jq -r .passwordFile <<<"$luks_info")
    user=$(nix eval --raw "$FLAKE#nixosConfigurations.$host.config.my.identity.user")
    read -rsp "LUKS passphrase: " pass
    echo
    write_keyfile "$password_file" "$pass"
    unset pass
    cryptsetup open --test-passphrase --key-file="$keyfile" "$luks_dev" ||
        die "the passphrase does not unlock $luks_dev"
    # Opens and mounts only what is not already mounted.
    disko --mode mount --flake "$FLAKE#$host"
    # nixos-enter's own check; the system profile is a link into /mnt/nix/store,
    # which does not resolve from outside the chroot.
    [ -e /mnt/etc/NIXOS ] ||
        die "no installed system on $luks_dev; run 'provision install'"
    configure_target "$host" "$user" "$luks_dev"
}

cmd_finish() {
    local host=$1 luks_info luks_dev
    if [ "$(efi_var SecureBoot)" != 1 ] || [ "$(efi_var SetupMode)" != 0 ]; then
        die "Secure Boot is not enforcing yet. If keys are enrolled, set the firmware's OS Type to Windows UEFI mode."
    fi
    luks_info=$(resolve_disko_luks "$host")
    luks_dev=$(jq -r .luksDev <<<"$luks_info")
    sudo sbctl verify || true
    echo "Binding the TPM to Secure Boot state (PCR 7) and PCR 15 = 0, behind a PIN."
    echo "Unlock with the passphrase or recovery key, then choose the PIN:"
    sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-with-pin=yes \
        --tpm2-pcrs="7+15:sha256=$pcr15_zero" "$luks_dev"
    echo "Done: from the next boot the disk unlocks with the TPM PIN."
}

bad_usage() {
    usage >&2
    exit 64
}

case "${1:-}" in
    backup)
        [ $# -eq 2 ] || bad_usage
        cmd_backup "$2"
        ;;
    install)
        shift
        cmd_install "$@"
        ;;
    enroll)
        [ $# -le 2 ] || bad_usage
        cmd_enroll "${2:-amarna}"
        ;;
    finish)
        [ $# -le 2 ] || bad_usage
        cmd_finish "${2:-$(uname -n)}"
        ;;
    -h | --help) usage ;;
    *) bad_usage ;;
esac
