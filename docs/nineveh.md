# nineveh (Minisforum N5 Pro NAS)

`nineveh` is the always-on NAS on a Minisforum N5 Pro (Ryzen AI 9 HX PRO 370, 64GB DDR5 ECC, 128GB M.2 OS SSD, five 3.5" SATA bays). Root follows the same LUKS2 + Btrfs layout as `amarna`; the five SATA bays carry the ZFS pool `tank`.

## Hardware

| Component | Detail |
| --- | --- |
| CPU / iGPU | Ryzen AI 9 HX PRO 370 (12C/24T) / Radeon 890M |
| Memory | 64GB DDR5 ECC (2×32GB SO-DIMM), reported through `amd64_edac` and `hardware.rasdaemon` |
| OS disk | Stock 128GB M.2 NVMe, slot 1 (PCIe 4.0 x1) |
| Data disks | 5× 3.5" SATA bays behind a JMicron JMB58x AHCI controller |
| Network | 10GbE AQC113 or RTL8127 (check `lspci -nnk`), 5GbE RTL8126 |
| Other | 2× USB4, HDMI, PCIe x16 slot (×4), OCuLink |

`hosts/nineveh/default.nix` keeps the default 6.18 LTS kernel: it covers the iGPU, both NICs, and Family 1Ah EDAC, and OpenZFS 2.4 supports it from the binary cache. `linuxPackages_latest` would break the ZFS kernel module.

## UEFI firmware

Enter firmware setup with Del at power-on. The N5 Pro AMI firmware (BIOS 1.04 on `F8NAB`, 1.05 on `F8NAA`) supports both parts of the provision flow:

- **TPM 2.0**: Advanced > Trusted Computing reports `TPM 2.0 Device Found`, Vendor AMD, firmware 6.24, with Security Device Support enabled and the SHA256 PCR bank active. Nothing to turn on unless Security Device Support was disabled; `/dev/tpmrm0` appears on the live ISO.
- **Custom Secure Boot keys**: Security > Secure Boot opens the AMI Secure Boot Configuration form. It exposes Secure Boot, Secure Boot Mode (Standard or Custom), Restore Factory Keys, Reset To Setup Mode, and Expert Key Management for PK, KEK, db, and dbx.

Set the firmware up for `provision install`:

1. Security > Secure Boot > Secure Boot Mode: Custom.
2. If the keys are not factory defaults, select Restore Factory Keys so `dbx` is populated.
3. Delete only the Platform Key (Key Management > Platform Key > Delete; confirm "Removing 'PK' will reset the System to Setup/Audit Mode"). Leave `dbx` in place. Do not use Reset To Setup Mode: it deletes every Secure Boot key database, including `dbx`, and the install aborts on its empty-`dbx` check.
4. Save and exit, then boot the installer ISO. `provision install` checks `SetupMode = 1` and a non-empty `dbx` before touching the disk.
5. After Lanzaboote enrolls its keys on first boot, set Security > Secure Boot > Secure Boot = Enabled. The firmware only allows this in User Mode, after a PK is enrolled; `provision finish` then binds the TPM2 slot.

Set the fan curve here, enable restore on AC power loss for unattended use, and leave SVM and IOMMU enabled for virtual machines. If a different BIOS revision hides the Custom or key-management controls, or lacks the TPM device, fall back to `my.nixos.secureBoot.enable = false` and remove the TPM options from `hosts/nineveh/disko.nix`.

## Install

Provisioning follows [secure-boot.md](./secure-boot.md). Connect a monitor and keyboard to the N5 Pro, boot the NixOS installer ISO, and confirm only the 128GB OS SSD is present (`ls -l /dev/disk/by-id/nvme-*`); `hosts/nineveh/disko.nix` targets `/dev/nvme0n1`. Then:

```sh
nix run github:solforged/nix-config#provision -- install --fresh nineveh
```

On first boot Lanzaboote generates and enrolls its keys. After that, log in and run `nix run ~/src/nix-config#provision -- finish nineveh`.

## Headless management

`nineveh` is managed without a monitor over two tailnet paths: tailnet OpenSSH (TCP 22, `Fleet SSH` key and break-glass YubiKey) for root-level work, and Tern remote (UDP 8376) for interactive sessions. `my.tern.enable = true` installs Tern and `tern-remote.service` as a lingering user service bound to `tailscale0`; `my.autoUpdate.enable = true` runs the signed-pull timer every 30 minutes and applies verified `origin/main` fast-forwards with `nixos-rebuild switch`.

`my.nixos.secureBoot.tpm2Pin = false` makes `provision finish nineveh` bind the TPM2 slot without a boot PIN, so nineveh unlocks and returns to SSH and Tailscale without a keyboard or monitor.

The provisioned `~/src/nix-config` is an unversioned rsync snapshot, so replace it with a clone before switching by hand:

```sh
mv ~/src/nix-config ~/src/nix-config.snapshot
git clone https://github.com/solforged/nix-config.git ~/src/nix-config
```

The first manual switch enables Tern and auto-update from a checkout that contains them. Then `provision finish` binds the TPM2 slot and prompts for the LUKS passphrase or recovery key; run it under `sudo` so its nested `sudo` calls do not re-prompt:

```sh
sudo nixos-rebuild switch --flake ~/src/nix-config#nineveh
systemctl --user status tern-remote
sudo systemctl list-timers nix-config-auto-update.timer
sudo nix run ~/src/nix-config#provision -- finish nineveh
```

After that, signed pushes to `main` reach `nineveh` automatically; no SSH login is needed.

## ZFS data pool

The pool is not created during install, because its member disks are the HDDs, not the OS SSD. After the first boot, confirm the five disks by-id and create a RAID-Z2 pool:

```sh
ls -l /dev/disk/by-id/ata-*
sudo zpool create -o ashift=12 -O compression=zstd -O atime=off tank raidz2 \
  /dev/disk/by-id/ata-...
sudo zfs create tank/data
sudo chown admin:users /tank/data
```

Once `tank` exists, add `zfs.extraPools = [ "tank" ];` under `boot` in `hosts/nineveh/default.nix` and push. Declaring the pool before it exists makes `zfs-import-tank.service` wait 60 seconds and exit 1, which turns every `nixos-rebuild switch` (and therefore `nix-config-auto-update`) into exit status 4. After enabling it, `boot.zfs.extraPools` imports `tank` on every boot, `services.zfs.autoScrub` scrubs monthly, and `services.zfs.trim` is off because the pool is HDD-only. Datasets mount natively through ZFS. Set `com.sun:auto-snapshot=true` on a dataset and enable `services.zfs.autoSnapshot` if you want automatic snapshots.

Root stays on Btrfs on the 128GB SSD; it is not part of the pool.

## Samba share

`services.samba` exports `/tank/data` as the `data` share over `tailscale0` only (TCP 445, SMB2/3, no NetBIOS or winbind) with macOS `fruit` metadata streams. The Samba Unix account is `admin`; `/etc/samba/smbusers` maps the legacy `sol` username to it, so clients can authenticate as either `sol` or `admin` with the same Samba password.

After the dataset exists, set the one-time Samba password:

```sh
sudo smbpasswd -a admin
```

On `amarna`, create the root-owned credentials file used by `my.nixos.nas`, then switch:

```sh
printf 'username=sol\npassword=...\n' | sudo tee /etc/nix-config/nineveh-smb.cred >/dev/null
sudo chmod 600 /etc/nix-config/nineveh-smb.cred
nh os switch
```

`ls /mnt/nineveh/data` then triggers the automount. Other Codex services and shares are migrated separately.

## Verification

```sh
lspci -nnk | grep -iA3 ethernet   # AQC113 (atlantic) or RTL8126/RTL8127 (r8169)
sensors                           # k10temp, spd5118 DIMMs, amdgpu, NVMe, NICs
edac-util -v                      # ECC error counters
sudo dmidecode -t memory | grep -E 'Size|Type|Error Correction'
zpool status tank
```

## Known limits

- Fan speed and temperatures are controlled and visible only in the firmware fan curve. No mainline hwmon driver exists for the IT5571 EC, and out-of-tree drivers depend on the BIOS/EC revision.
- The 10GbE controller varies by unit (AQC113 per the spec, RTL8127 in some reviews); both drivers are in the 6.18 kernel.
- The XDNA 2 NPU needs Linux 7.0 or newer for mainline `amdxdna`; it is not available on the default kernel.
- Sleep and suspend targets are disabled: a NAS stays up, and one 10GbE driver revision froze its link after resume.
