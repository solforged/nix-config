# Keys, signing, and trust boundaries

This repository separates routine host access, terminal remoting, commit signing, remote privilege escalation, and agent secrets into explicit planes so locked screens or remote sessions never stall on unreachable desk hardware.

## Planes and host roles

Tailscale SSH stays disabled (`--ssh=false`) across every host. Credentials split across four independent planes.

### Plane 1: Routine fleet SSH (TCP 22) and workstation GitHub transport

Controllers and workstations use unattended hardware-bound per-host keys. On `amarna`, `ssh-tpm-agent` seals a P-256 key inside the host TPM2. On `hyperion` and `aster`, `bulla-se-agent` stores a non-exportable P-256 key in Apple's Secure Enclave with `AfterFirstUnlock` and no Touch ID prompt. Static public keys stay in `profiles/identity.nix` so host-to-host SSH never depends on `nineveh`.

### Plane 2: Tern remote (UDP 8376)

Interactive sessions over Tailscale read the Nix-managed block of `0600 ~/.ssh/authorized_keys` (`phoneTernKeys`, `leafTernKeys`, `fleetControllerKeys`, and legacy `fleetSshKeys`). `my.tern.remote` runs with `--relay none --no-stun --no-portmap`.

### Plane 3: High-trust Git signing and remote `sudo` (Bulla)

A Go tailnet hub on `nineveh` (`my.bullaHub`) seals two domain-separated Ed25519 keys to `nineveh`'s TPM2 (`bulla-git-sign` and `bulla-auth`), backed up with `age` to both YubiKey PIV Slot 82 recipients. Callers authenticate through Tailscale LocalAPI `WhoIs`. The hub serves cryptographically parsed commit or PAM details over Tailscale Let's Encrypt HTTPS and pushes tap-to-approve notifications through tailnet-only `ntfy-sh` (WebSockets, zero Google FCM) to `neos`. Any enrolled WebAuthn passkey (`neos`, `hyperion`, `amarna`, `aster`, or YubiKey) can approve once or grant a scoped 5-minute batch lease.

### Plane 4: Agent secrets (`fnox`) and human passwords (1Password)

Human passwords, TOTP, and passkeys live in 1Password (`my.onePassword`): the `op` CLI is on every host, and the desktop app that backs the browser extension is on workstations. Shared agent secrets in `fnox` read the 1Password `Agents` vault through a read-only service account; `my.fnox.useAgeFleetProvider` switches them to multi-recipient `age` and is off by default. On `amarna`, 1Password's system unlock goes through polkit, which accepts a fingerprint, the YubiKey, or the login password.

1Password does not serve SSH or Git signing while `my.bulla.useForFleetSsh` and `my.bulla.useForGitSigning` are on; planes 1 to 3 own those.

| Host | Role | Outbound TCP 22 | Tern remote | GitHub transport | Signing and remote `sudo` |
| --- | --- | --- | --- | --- | --- |
| `hyperion` | Controller (macOS) | All five hosts (`bulla-se-agent`) | Inbound + outbound | `bulla-se-agent` | Local `bulla` shim → `nineveh` hub |
| `amarna` | Controller (NixOS) | All five hosts (`ssh-tpm-agent`) | Inbound + outbound | `ssh-tpm-agent` | Local `bulla` shim → `nineveh` hub |
| `aster` | Leaf workstation (macOS) | None | Inbound + outbound (`leafTernKeys`) | `bulla-se-agent` | Local `bulla` shim → `nineveh` hub |
| `sigil` | Headless leaf (macOS) | None | Inbound | `bulla` auth key | Local `bulla` shim → `nineveh` hub |
| `nineveh` | Headless NAS and trust hub (NixOS) | None | Inbound | Read-only `auto-update` | Hosts `bulla-hub`, `ntfy-sh` |
| `neos` | Universal approver (Pixel 11 Pro) | None | Outbound (`phoneTernKeys`) | Termux backup key | `ntfy` WebSocket push + Android passkey approver |

## Domain separation and Temenos isolation

- `bulla-git-sign` signs only Git `SSHSIG` (`namespace="git"`, `sha512`) objects parsed directly from raw commits or annotated tags on the hub.
- `bulla-auth` rejects every `SSHSIG`-prefixed payload and signs OpenSSH `SSH_MSG_USERAUTH_REQUEST` (`sigil` GitHub pushes), `pam_rssh` challenges, and domain-separated (`bulla-action-v1\n`) single-use host-action attestations (mutually excluded from auth signing). It belongs in `/etc/nix-config/sudo-authorized-keys`, never in `/etc/nix-config/tailnet-ssh-authorized-keys`.
- `bulla-se-agent` refuses `SSHSIG` payloads so unattended workstation keys cannot sign Git commits.
- Temenos microVMs never receive host `~/.ssh`, `ssh-tpm-agent`, `bulla-se-agent`, 1Password state, or `fnox` age keys. Instead, `temenos-daemon` splices `v.sock_4002` exclusively to the host's `bulla agent --temenos-socket` bridge, which hard-rewrites requests onto `/api/v1/sandbox/*` (including `/api/v1/sandbox/action`). The hub tags those requests `temenos@<host>`, denies `pam-sudo`, disables 5-minute leases, badges the approval page, and enforces a strict per-minute rate limit. Inside a session, `temenos-host` (`nix-check`, `nix-build`, `nix-switch`) pairs a session-bound host challenge nonce with a Bulla passkey attestation verified locally by `temenos-daemon` against `my.identity.bullaAuthKey`.

## Remote `sudo` and PAM gating

Local and remote `sudo` no longer stall on unreachable desk prompts:

- On NixOS (`amarna`, `nineveh`), `sudo-rs` sets `timestamp_timeout=10` and preserves `SSH_AUTH_SOCK`. A `pam_exec` gate (`nix-config-pam-is-remote`) checks `SSH_CONNECTION`, `SSH_TTY`, `tern-remote.service`/`sshd.service` cgroups, and `hyprlock`. Local unlocked sessions tap the plugged-in YubiKey Nano (`pam_u2f`); remote, Tern, locked, or headless sessions skip `pam_u2f` and authenticate through `pam_rssh` (`bulla-auth` passkey approval) with password fallback.
- On macOS (`hyperion`, `aster`, `sigil`), `sigil` disables `pam_tid` (`my.sudo.headless = true`). Workstations use OpenPAM `pam_reattach` with `ignore_ssh` plus native `pam_tid` (which skips SSH and locked sessions automatically); `my.sudo.enableRssh` defaults to NixOS until `libpam_rssh.dylib` is verified under macOS SIP.

## Git signing, phone backup, and `auto-update`

Local commits stay unsigned (`commit.gpgsign = false`). Before pushing protected repositories, run `git sign && git push` (`git sp`). With `my.bulla.useForGitSigning = true`, Git and Jujutsu invoke `bulla-git-sign`, print a clickable tailnet approval link, and push a notification to `neos`. Approving with a 5-minute `(host, git-sign)` lease covers multi-commit rebases in one tap.

If `nineveh` is offline, `neos` retains its Termux backup key (`my.identity.phoneSigningKeys`) for `scripts/approve-push`:

```sh
./scripts/approve-push feat/my-change
./scripts/approve-push --dry-run feat/my-change
```

On `sigil`, `aster`, `amarna`, and `nineveh`, `modules/services/auto-update/` fetches `origin/main` every 30 minutes, enforces strict fast-forward ancestry from `last-applied-rev`, and verifies `%G? == G` for every new commit against the Nix-store-pinned `allowed_signers` file before running `darwin-rebuild switch` or `nixos-rebuild switch`. See [bulla-cutover.md](./bulla-cutover.md) for initial provisioning and clean-slate re-signing.

## YubiKey hardware inventory and break-glass

Two visually identical YubiKey 5C Nano tokens (firmware `5.7.4`, USB interfaces `FIDO` and `CCID`, `Yubico OTP` disabled, FIDO2 PIN set, OATH and OpenPGP empty) remain enrolled for break-glass SSH (`verify-required`), local NixOS `pam_u2f` (`origin = appid = pam://nix-config`), WebAuthn approval on `nineveh`, and PIV Slot 82 recovery (`age-plugin-yubikey`). Identify a plugged-in token with `ykman info`:

| Role | Serial | FIDO2 SSH resident user | PIV Slot 82 (`age-plugin-yubikey`) |
| --- | --- | --- | --- |
| Primary | `35904923` | `nix-config-primary` | `nomos-primary` (`age1tag1q2xxhz6gm9v3jvk2k4ud94fpa9p0l6rvg6fushf0zcpdcpdmdzgf5a3p3uw`) |
| Backup | `27235456` | `nix-config-backup` | `nomos-backup` (`age1tag1qvjk8kdulzd5kxq7sxc2f85zw7lgkfa2v68suxrsfx5k7rpfzc0ry9fudtt`) |

To recover any host with only a YubiKey, fetch its resident stub key with `nix shell nixpkgs#openssh -c ssh-keygen -K` (PIN and touch required) and pass the stub file to `ssh -i`.
