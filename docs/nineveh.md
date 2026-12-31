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

The pool is not created during install, because its member disks are the HDDs, not the OS SSD. After the first boot, create the RAID-Z2 pool `tank` and split child datasets by workload (`hosts/nineveh/storage.nix` configures `sanoid` snapshots and monthly scrubs; `trim` stays off for HDDs):

- `tank/data` (`/tank/data`, `recordsize=128K`) — personal files, static Codex `Photos` archive, `Sync` for Syncthing; snapshotted by `sanoid`.
- `tank/media` (`/tank/media`, `recordsize=1M`) — `Movies`, `Shows`, `Anime`, `Books`; curated child datasets `tank/media/{music,audiobooks,podcasts}` mount at `/tank/media/{Music,Audiobooks,Podcasts}` and are snapshotted daily.
- `tank/photos` (`/tank/photos`, `recordsize=1M`) — Immich managed library for phone backups; snapshotted.
- `tank/backups/{homeassistant,postgres}` — isolated backup datasets for Home Assistant SMB and nightly `postgresqlBackup` dumps; snapshotted.
- `tank/apps/{postgres,state,cache}` — app databases (`recordsize=16K`, `logbias=throughput` for Postgres), configs/SQLite state, and unsnapshotted caches (Jellyfin metadata/trickplay, Immich ML models, Attic chunks). Jellyfin transcode scratch mounts as a 16 GiB RAM `tmpfs` at `/tank/apps/cache/jellyfin/transcodes`.

Root stays on Btrfs on the 128GB SSD so `/nix/store` and `/var/lib/bulla` never compete with app caches.

## Samba shares

`services.samba` exports three tailnet-only shares over `tailscale0` (TCP 445, SMB2/3, no NetBIOS or winbind) with macOS `fruit` streams:

- `data` (`/tank/data`) and `media` (`/tank/media`, setgid `media`) for `admin` (with `/etc/samba/smbusers` mapping legacy `sol` to `admin`).
- `ha-backups` (`/tank/backups/homeassistant`, non-browsable) restricted to the `ha_backup` system user.

Set the one-time Samba passwords on `nineveh` (store both in 1Password; `admin` is the password used by the legacy `sol` username):

```sh
ssh -tt nineveh 'sudo smbpasswd -a admin'
ssh -tt nineveh 'sudo smbpasswd -a ha_backup'
ssh nineveh 'sudo pdbedit -L'
```

On `amarna`, create the root-owned credential file for `my.nixos.nas` (`username=sol` and the `admin` Samba password), switch, and trigger the automounts:

```sh
sudo install -d -m 0700 /etc/nix-config
sudo install -m 0600 /dev/null /etc/nix-config/nineveh-smb.cred
sudoedit /etc/nix-config/nineveh-smb.cred   # username=sol, password=...
nh os switch
ls /mnt/nineveh/data /mnt/nineveh/media
```

Accessing `/mnt/nineveh/data` or `/mnt/nineveh/media` triggers the automounts, and `beets` uses `/mnt/nineveh/media/Music`. On `hyperion` and `aster`, mount `smb://sol@nineveh/data` and `smb://sol@nineveh/media` in Finder with the same `admin` Samba password (or connect as `admin` directly).

### FileBrowser (retired)

FileBrowser 2.63.23 was retired on 2026-12-31 after upstream archived the project on 2026-09-01. The `filebrowser` service, bind mounts, and `svc:files` Tailscale Service were removed from the nineveh config and tailnet policy; run `nh os switch` on nineveh to stop the unit and clear its stale serve handler. Its state remains at `/tank/apps/state/filebrowser` for migration to a replacement; SMB remains the file access path.

## Tailnet services and secrets

`nineveh` is tagged `tag:nas` and exposes web applications exclusively as Tailscale Services (`svc:*`) via `my.tailscaleServices` (`modules/services/tailscale-services`). Every backend binds to `127.0.0.1` and receives automatic Let's Encrypt HTTPS and per-service Tailscale ACL isolation:

| Service | URL | Backend |
| --- | --- | --- |
| Jellyfin (Radeon 890M VA-API) | `https://jellyfin.ostrich-rigel.ts.net` | `127.0.0.1:8096` |
| Audiobookshelf | `https://audiobooks.ostrich-rigel.ts.net` | `127.0.0.1:8000` |
| Kavita (books) | `https://books.ostrich-rigel.ts.net` | `127.0.0.1:5000` |
| Navidrome (`beets` library) | `https://music.ostrich-rigel.ts.net` | `127.0.0.1:4533` |
| Immich | `https://photos.ostrich-rigel.ts.net` | `127.0.0.1:2283` |
| Seerr | `https://requests.ostrich-rigel.ts.net` | `127.0.0.1:5055` |
| qBittorrent | `https://qbit.ostrich-rigel.ts.net` | `127.0.0.1:8080` |
| Prowlarr | `https://prowlarr.ostrich-rigel.ts.net` | `127.0.0.1:9696` |
| Sonarr | `https://sonarr.ostrich-rigel.ts.net` | `127.0.0.1:8989` |
| Radarr | `https://radarr.ostrich-rigel.ts.net` | `127.0.0.1:7878` |
| Bazarr | `https://bazarr.ostrich-rigel.ts.net` | `127.0.0.1:6767` |
| Lidarr | `https://lidarr.ostrich-rigel.ts.net` | `127.0.0.1:8686` |
| Syncthing (sync on `tailscale0:22000`) | `https://syncthing.ostrich-rigel.ts.net` | `127.0.0.1:8384` |
| Attic Nix binary cache | `https://cache.ostrich-rigel.ts.net` | `127.0.0.1:8082` |
| Hermes Agent (isolated MicroVM) | `https://hermes.ostrich-rigel.ts.net` | `10.200.91.2:9120` |

Secret-dependent services stay dormant (`ConditionPathExists`) until their root-owned `0600` files exist under `/etc/nix-config/`:

- `/etc/nix-config/atticd.env` — `ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64=...` (`openssl genrsa -traditional 4096 | base64 -w0`).
- `/etc/nix-config/hermes-op.env` — `OP_SERVICE_ACCOUNT_TOKEN=...` for a dedicated read-only 1Password service account scoped to a Hermes-only vault.
- `/etc/nix-config/hermes-session-token` (optional) — static `HERMES_DASHBOARD_SESSION_TOKEN` staged into the MicroVM when present.
- `/etc/nix-config/kavita-token-key` — Kavita JWT signing key (`head -c 64 /dev/urandom | base64 --wrap=0`).

### Books (Kavita and bookarr)

`bookarr` runs on `amarna` (`my.bookarr`, UI at `http://amarna.ostrich-rigel.ts.net:8790`, tailnet only) and writes through the `media` Samba mount into `/tank/media/Books`. Requests search Project Gutenberg first and Many Archives (`/find?group=books`) second, download the selected EPUB or PDF, verify its size and format, and place it at `<Author>/<Title> (Year)/<Title>.<ext>`.

Create the Kavita token key once on `nineveh` before switching (Kavita stays dormant until it exists):

```sh
sudo sh -c 'head -c 64 /dev/urandom | base64 --wrap=0 > /etc/nix-config/kavita-token-key && chmod 600 /etc/nix-config/kavita-token-key'
```

The `svc:books` service needs the same tailnet policy grant and auto-approver entry as the other `svc:*` names. Then open `https://books.ostrich-rigel.ts.net`, create the Kavita admin account, and add a Book library at `/tank/media/Books`. Run a library scan from the dashboard after `bookarr` imports a book.

### Hermes gateway

`my.ai.hermes.gateway` runs `hermes gateway run --external-supervisor` inside a dedicated NixOS `microvm.nix` (`cloud-hypervisor`) guest (4 vCPU, 8 GiB RAM with free page reporting). Only `/tank/apps/state/hermes` (ZFS `sanoid` snapshots), `/tank/apps/cache/hermes`, the wiki described below, `/nix/store` (read-only), and a staged read-only secrets directory cross into the guest. Host `nftables` rules drop every new connection from `hermes-vm0` to `nineveh`, RFC 1918 LAN subnets, and the tailnet (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`), keeping host loopback services (`ntfy-sh:2586`, NAS apps), `/var/lib/bulla`, and `/tank/*` out of reach. Policy routing sends VM internet egress directly out `nineveh`'s WAN gateway, bypassing Mullvad exit nodes so Nous Portal, LLM APIs, and web search avoid exit-IP challenges.

The gateway guest links the official `hermes-mobile-app-connector` plugin into Hermes's plugins directory and enables it in the managed config, so Hermes Mobile notifications and paired device tools work without `hermes plugins install`.

Before connecting clients, add an `autoApprovers` entry and tailnet ACL grant allowing `hyperion`, `amarna`, and `neos` to reach `svc:hermes:443`. Then seed `/etc/nix-config/hermes-op.env` (`0600`), start the VM, and enroll Nous Portal OAuth and 1Password secrets inside the guest via `sudo hermes-vm`:

```sh
sudo systemctl start microvm@hermes
sudo hermes-vm auth add nous
sudo hermes-vm webapp register --public-url https://hermes.ostrich-rigel.ts.net
sudo hermes-vm secrets onepassword set PROVIDER_API_KEY 'op://Hermes/item/field'
sudo hermes-vm config set secrets.onepassword.enabled true
sudo hermes-vm secrets onepassword sync
sudo hermes-vm model
sudo hermes-vm restart
sudo hermes-vm status
```

#### Gateway memory

`my.ai.hermes.gateway.nota.enable` makes Nota the gateway's only memory. The host runs Obsidian Sync on `/tank/apps/state/hermes-wiki` and shares that folder into the VM at `/var/lib/hermes-wiki`, with `~/wiki` linked to it. The Obsidian login stays on the host in `/var/lib/hermes-wiki-sync`. After the first switch, sign in once and check both ends:

```sh
sudo hermes-vm wiki-login memory-wiki
systemctl status hermes-wiki-sync
sudo hermes-vm memory status
```

The agent can edit any wiki page, and Obsidian Sync carries the change to every device. The host's `ob` ignores symlinks, so the VM can't use one to read the login. Facts the gateway learns sync like everything else, so `nota fact` lists them on any host.

To undo it, set the option to `false` and switch. The settings live in the VM's managed config, so a rollback also restores the built-in memory.

Hardware and service failures (ZFS ZED, `smartd`, EDAC ECC checks, and critical unit `OnFailure=` hooks) publish locally to `http://127.0.0.1:2586/nineveh-alerts` on `nineveh`'s tailnet-only `ntfy-sh` server (subscribe to `nineveh-alerts` on `neos`).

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
