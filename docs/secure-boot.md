# Bare-metal NixOS provisioning and Secure Boot

Bare-metal NixOS hosts (`amarna`, `nineveh`) install through `nix run .#provision` (`lib/provision.nix` and `lib/provision.sh`). The flow pairs each host's `disko.nix` with `modules/system/nixos/secure-boot.nix` (Lanzaboote) so disk encryption, UEFI Secure Boot, and TPM2 unlock bind cleanly from the first boot.

## Disk layout and trust model

`hosts/amarna/disko.nix` and `hosts/nineveh/disko.nix` partition the target NVMe drive into a 1 GiB FAT32 `ESP` (`/boot`, `umask=0077`) and a LUKS2 `cryptroot` volume formatted with Btrfs subvolumes `@` (`/`), `@home` (`/home`), `@nix` (`/nix`), and `@log` (`/var/log`) mounted with `compress=zstd,noatime`. On `nineveh` the target is the stock 128GB M.2 OS SSD; the ZFS data pool on the five SATA bays is created after first boot ([nineveh.md](./nineveh.md)).

`crypttabExtraOpts` sets `tpm2-measure-pcr=yes` and `tpm2-device=auto`. Unlocking `cryptroot` measures the volume key into PCR 15, so sealing the TPM2 unlock slot to `PCR 7` (Secure Boot state) and `PCR 15 = 0` prevents a swapped root volume from replaying the TPM policy. `fido2-device=auto` is omitted because `tpm2-measure-pcr=yes` disables systemd's token plugins, and its fallback FIDO2 path aborts boot with `-ENXIO` instead of prompting for the passphrase when no FIDO2 token is enrolled.

`modules/system/nixos/secure-boot.nix` replaces stock `systemd-boot` with Lanzaboote (`/var/lib/sbctl`), generates signing keys automatically on first boot, and enrolls them alongside Microsoft's keys (needed for NVIDIA GPU option ROMs). `modules/system/nixos/hardening.nix` also sets `security.protectKernelImage = true` so `kexec` cannot load an unsigned kernel past Secure Boot.

## Step 1: Back up the existing system (optional)

Skip this step for a clean install with `--fresh`. To carry over an existing system, mount an external USB drive formatted as `ext4` or `exFAT` (not FAT32, which caps files at 4 GiB) and run:

```sh
nix run ~/src/nix-config#provision -- backup /mnt/usb
```

`provision backup` creates `<host>-backup.tar.zst` containing `/home/<user>` (excluding `.cache`, Steam, containers, and Trash), `/var/lib/tailscale`, and any `/etc/nix-config/*-smb.cred` files.

The archive is compressed, not encrypted. Use an encrypted destination and test the archive before erasing the old disk (`zstd -t /mnt/usb/amarna-backup.tar.zst`). Check that you can unlock the destination from the installer without the old system.

## Step 2: Prepare UEFI firmware

Reboot into UEFI firmware setup and open Secure Boot > Key Management. On the N5 Pro's AMI firmware (`nineveh`), set Security > Secure Boot > Secure Boot Mode to Custom first; the key management entries live in that submenu ([nineveh.md](./nineveh.md)).

1. Select Restore Factory Keys so `dbx` (revocation database) is populated.
2. Delete only the Platform Key (PK) so the firmware enters Setup Mode while keeping `dbx` intact.
3. Save and boot the NixOS installer ISO. For `amarna` (MediaTek MT7927 Wi-Fi 7 and RTX PRO 6000 Blackwell) or `nineveh` (Minisforum N5 Pro, which also needs AMD fTPM enabled, see [nineveh.md](./nineveh.md)), build `packages.x86_64-linux.installer-iso` on demand with the `Build installer ISO` GitHub Actions workflow.

From a root shell on the live ISO, confirm the NVMe device matches the host's `disko.nix` (`ls -l /dev/disk/by-id/nvme-*`) and, when restoring a backup, mount the USB drive outside `/mnt` (for example `/media/usb`), because `disko` mounts the new system under `/mnt`.

## Step 3: Erase, restore, and install

Before erasing anything, verify that the live ISO can evaluate the full target [from a cold store](./bootstrap.md#before-starting-from-a-cold-store). Pin one revision for the preflight and install so a push cannot change the target between them. From the live ISO as root:

```sh
ref=github:solforged/nix-config
rev=$(nix flake metadata --json "$ref" | jq -er .revision)
export FLAKE="$ref/$rev"
nix eval --raw "$FLAKE#nixosConfigurations.amarna.config.system.build.toplevel.drvPath"
```

Stop on any error. Evaluation alone does not download the whole system. Check network and cache access as well. The examples below use `amarna`; substitute `nineveh` for the NAS. To restore a backup archive:

```sh
nix run "$FLAKE#provision" -- install /media/usb amarna
```

For a clean install without a backup archive:

```sh
nix run "$FLAKE#provision" -- install --fresh amarna
```

Before touching the disk, `provision install` verifies `SetupMode = 1`, non-empty `dbx`, `/dev/tpmrm0`, the target block device derived from `disko.devices.disk`, and `<host>-backup.tar.zst` (unless `--fresh` is passed). After confirmation and LUKS passphrase entry (held on installer tmpfs and shredded on exit), it performs these steps in order:

1. Runs `nvme format` cryptographic erase (falling back to user-data erase if the drive does not advertise crypto erase) so remapped flash retains no old plaintext.
2. Partitions, encrypts, formats, and mounts the disk through `disko`.
3. Restores `<host>-backup.tar.zst` into `/mnt` with numeric owners, ACLs, and extended attributes preserved (skipped when `--fresh` is passed).
4. Runs `nixos-install --flake ... --no-root-passwd --no-channel-copy` using the host's configured binary caches.
5. Prompts to enroll one or more YubiKey FIDO2 disk-unlock slots and creates a LUKS recovery key (store it in 1Password or offline).
6. Runs `userborn` inside `/mnt` and prompts for the login password of the primary user.

## Step 4: Enroll Secure Boot keys on first boot

Remove the USB drive and reboot, unlocking `cryptroot` with the LUKS passphrase or an enrolled YubiKey. On this first boot, Lanzaboote generates keys under `/var/lib/sbctl` and reboots automatically so `systemd-boot` enrolls them into the firmware while Setup Mode is active; the firmware may reboot once more.

If `SetupMode` becomes `0` while `SecureBoot` remains `0`, enter UEFI setup and change the Secure Boot OS Type to Windows UEFI mode. On `nineveh`, set Security > Secure Boot > Secure Boot to Enabled instead; the AMI firmware allows that only in User Mode.

## Step 5: Bind TPM2 unlock

Log in to the booted system and finish TPM enrollment:

```sh
nix run ~/src/nix-config#provision -- finish
```

`provision finish` checks that `SecureBoot = 1` and `SetupMode = 0`, runs `sudo sbctl verify`, and runs `systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs="7+15:sha256=0000...0000"` against the LUKS partition. With the default `my.nixos.secureBoot.tpm2Pin = true`, it adds `--tpm2-with-pin=yes` and prompts for a new PIN; from the next boot the disk unlocks with that PIN. Headless hosts such as `nineveh` set `tpm2Pin = false` and enroll without a PIN so they reboot unattended. The token stays sealed to Secure Boot state (PCR 7) and PCR 15 = 0, and the passphrase, YubiKey, and recovery slots remain as fallbacks.

## Re-enrollment and recovery

If `nixos-install` completed but YubiKey, recovery key, or password setup was interrupted, boot the NixOS ISO and rerun only the final stage without wiping the disk (use `nineveh` instead of `amarna` for the NAS):

```sh
nix run github:solforged/nix-config#provision -- enroll amarna
```

After a UEFI firmware update or Secure Boot database change invalidates PCR 7, unlock the disk with the fallback LUKS passphrase, an enrolled YubiKey, or the recovery key, then rerun `nix run ~/src/nix-config#provision -- finish` to reseal the TPM2 slot.
