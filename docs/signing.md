# Keys, signing, and trust boundaries

This repository separates network shell access, terminal remoting, commit signing, and agent secret access into explicit boundaries so compromised agents or leaf devices cannot escalate across the fleet.

## Two-plane SSH access

Tailscale SSH stays disabled (`--ssh=false`) across every host. Inbound remote access splits into two independent planes.

### Plane 1: Tailnet OpenSSH (TCP 22)

All five hosts run OpenSSH restricted to Tailscale, reading only the root-owned `/etc/nix-config/tailnet-ssh-authorized-keys` file. Every server enforces `AllowUsers admin`, `PasswordAuthentication no`, `AllowTcpForwarding no`, `AllowAgentForwarding no`, `X11Forwarding no`, and `PermitTunnel no`.

On macOS (`hyperion`, `aster`, and `sigil`), a dedicated `org.nixos.nix-config-tailnet-sshd` LaunchDaemon listens on `127.0.0.1:22022` and publishes port 22 via `tailscale serve --bg --tcp=22 tcp://127.0.0.1:22022` (published automatically on `sigil` with `my.tailnetSsh.autoPublish = true`). On NixOS (`amarna`, `nineveh`), `services.openssh` accepts connections only on `tailscale0:22`, with `services.tailscale.useRoutingFeatures = "client"` configured for exit-node compatibility.

Hosts divide into controllers and leaves:

| Host | Role | Outbound fleet SSH aliases | 1Password `agent.toml` keys | Inbound OpenSSH keys |
| --- | --- | --- | --- | --- |
| `hyperion` | Controller (macOS) | All five hosts | `GitHub`, `Fleet SSH` | `Fleet SSH` (+ break-glass) |
| `amarna` | Controller (NixOS) | All five hosts | `GitHub`, `Fleet SSH` | `Fleet SSH` (+ break-glass) |
| `aster` | Leaf workstation (macOS) | None | `GitHub` only | `Fleet SSH` (+ break-glass) |
| `sigil` | Headless leaf (macOS) | None | None (CLI only) | `Fleet SSH` (+ break-glass) |
| `nineveh` | Headless leaf NAS (NixOS) | None | None (CLI only) | `Fleet SSH` (+ break-glass) |

Only controllers enable `my.ssh.fleetAliases = true` and `my.onePassword.allowFleetSsh = true`. The shared `Fleet SSH` key in `my.identity.fleetSshKeys` authorizes inbound OpenSSH on all five hosts while remaining inaccessible to leaf machines.

### Plane 2: Tern remote (UDP 8376)

The Android phone (`neos`, Google Pixel 11 Pro) never receives TCP 22 OpenSSH access. Interactive sessions from `neos` use Tern remote over Tailscale (`UDP 8376`), which reads writable `0600 ~/.ssh/authorized_keys`. Home Manager activation rewrites a marked `nix-config` block in `~/.ssh/authorized_keys` with every public key in `my.identity.phoneTernKeys` and `my.identity.fleetSshKeys`, leaving entries added by `tern remote pair` outside the block untouched. This lets both `neos` and controller workstations connect over Tern remote, and removing a key from `my.identity` revokes it on the next switch. `my.tern.remote` runs the service with `--relay none`, `--no-stun`, and `--no-portmap`, so it uses no public relay and asks the router for no port. On NixOS (`amarna`, `nineveh`) it is `tern-remote.service`, a lingering user service, with UDP 8376 open on `tailscale0` only. On `hyperion` and `aster` it is the `so.stencil.tern.remote` LaunchAgent, in place of the one `tern remote install` writes. There a root LaunchDaemon loads pf rules into the `com.apple/nix-config-tern-remote` anchor, which drop UDP 8376 from everything but loopback and tailnet addresses.

## Git signing and phone approval

### Desk workflow (1Password SSH Agent)

Local commits stay unsigned (`commit.gpgsign = false`) so editors and coding agents never block on biometric prompts. Workstations use `gpg.format = "ssh"` with 1Password's `op-ssh-sign` and stock `/usr/bin/ssh` on macOS (without a duplicate `ssh-agent`).

Before pushing to protected repositories, sign outgoing commits in one tap:

```sh
git sign
git push
```

The `nix-config-git-sign` helper re-signs unpushed commits on the current branch. The global `pre-push` hook, a config-based Git hook that runs alongside each repository's own hooks, scans outgoing commits with `gitleaks` in every repository and requires a strictly trusted `G` signature against `allowed_signers` on `solforged/nix-config` and any repository with `git config nix-config.requireSignedPush true`.

### Phone approval from Android Termux (`neos`)

Agents on headless or remote hosts push unsigned work to a feature branch without holding push credentials for `main`. From Termux on `neos`, approve and sign the branch with `scripts/approve-push`:

```sh
./scripts/approve-push feat/my-change
./scripts/approve-push --dry-run feat/my-change
```

The script checks for a clean working tree, fetches both branches, and verifies strict fast-forward ancestry and linear history. After showing `git log --stat` and confirming, it re-signs the new commits with the phone's dedicated ed25519 key (listed in `my.identity.phoneSigningKeys` and on GitHub), verifies `%G? == G`, and pushes `main`.

Input updates arrive the same way. Every Monday `.github/workflows/update-flake-lock.yml` runs `nix flake update` and the flake checks, pushes the result to `update/flake-lock`, and opens a pull request. Its commits are unsigned, so `main` only moves when you run `./scripts/approve-push update/flake-lock`.

### GitHub Rulesets and `sigil` signed pull

Configure a GitHub Ruleset on `solforged/nix-config` (`main`) that requires signed commits and linear history and blocks force pushes and deletion. Leave required status checks off: signing gives a commit a new ID, so CI has never run on the commit you push.

On `sigil`, `aster`, `amarna`, and `nineveh`, `modules/services/auto-update/` runs `nix-config-auto-update` as a root LaunchDaemon (macOS) or systemd timer (NixOS) every 30 minutes. It fetches `origin/main` and enforces strict fast-forward progression from the last applied revision. It verifies `%G? == G` for the new tip and every commit since that revision against the Nix-store-pinned `allowed_signers` file (failing closed when empty), then applies `darwin-rebuild switch` or `nixos-rebuild switch`.

A refused or failed update is only recorded in `/var/log/nix-config-auto-update.log` on the Macs and in the journal of `nix-config-auto-update.service` on the NixOS hosts, and the updater tries again every 30 minutes. On a host where you also make changes, such as `amarna`, the updater replaces a generation switched from unpushed work the next time `main` moves. If `main` was rewritten after a host applied it, every run refuses until you remove the recorded revision under `/var/db/nix-config-auto-update` or `/var/lib/nix-config-auto-update`. The same holds once `main` has a commit that you did not sign, such as a merge made on github.com. The run after the removal checks the newest commit only, so read what an unsigned commit changed first. `tldr fleet-update` has the commands to compare `sigil` with `main` and to recover.

## 1Password `Agents` vault and `fnox`

Agent secret access uses a dedicated read-only 1Password Service Account scoped solely to the `Agents` vault, avoiding interactive desktop approval dialogs inside subshells or SSH sessions.

`modules/security/secrets/` merges `[audit]`, `[mcp]` (`exec` and `request_secret`, omitting `get_secret`), and `[providers.op]` (`vault = "Agents"`) into `~/.config/fnox/config.toml` (`0600`) while keeping host-local providers and keys intact. Store `OP_SERVICE_ACCOUNT_TOKEN` once per host under the local age provider (`age-plugin-se` on macOS) with `env = false` so `fnox exec` never exposes the token to child processes:

```sh
fnox set OP_SERVICE_ACCOUNT_TOKEN --provider age-se --env false -g
```

Coding harnesses register `fnox mcp` so agents can run commands with secrets injected and stdout/stderr scrubbed to `[REDACTED]` without reading raw secret values.

## YubiKey hardware inventory and break-glass

Two visually identical YubiKey 5C Nano tokens (firmware `5.7.4`, USB interfaces `FIDO` and `CCID`, `Yubico OTP` disabled, FIDO2 PIN set, OATH and OpenPGP empty) hold resident break-glass SSH keys (`verify-required`) and NixOS `pam_u2f` registrations (`origin = appid = pam://nix-config`). Identify which physical key is plugged in with `ykman info`:

| Role | Serial | FIDO2 SSH resident user | PIV Slot 82 (`age-plugin-yubikey`) |
| --- | --- | --- | --- |
| Primary | `35904923` | `nix-config-primary` | `nomos-primary` (`age1tag1q2xxhz6gm9v3jvk2k4ud94fpa9p0l6rvg6fushf0zcpdcpdmdzgf5a3p3uw`) |
| Backup | `27235456` | `nix-config-backup` | `nomos-backup` (`age1tag1qvjk8kdulzd5kxq7sxc2f85zw7lgkfa2v68suxrsfx5k7rpfzc0ry9fudtt`) |

Both keys are enrolled in `my.identity.yubikeySshKeys` and `my.identity.yubikeyU2fKeys` in `profiles/identity.nix`. To log in to any host from a recovery machine with only a YubiKey, fetch its resident stub key with `nix shell nixpkgs#openssh -c ssh-keygen -K` (PIN and touch required) and pass the downloaded `id_ed25519_sk_rk_nix-config-*` file to `ssh -i`.
