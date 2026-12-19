# Keys, signing, and trust boundaries

This repository separates network shell access, terminal remoting, commit signing, and agent secret access into explicit boundaries so compromised agents or leaf devices cannot escalate across the fleet.

## Two-plane SSH access

Tailscale SSH stays disabled (`--ssh=false`) across every host. Inbound remote access splits into two independent planes.

### Plane 1: Tailnet OpenSSH (TCP 22)

All four hosts run OpenSSH restricted to Tailscale, reading only the root-owned `/etc/nix-config/tailnet-ssh-authorized-keys` file. Every server enforces `AllowUsers admin`, `PasswordAuthentication no`, `AllowTcpForwarding no`, `AllowAgentForwarding no`, `X11Forwarding no`, and `PermitTunnel no`.

On macOS (`hyperion`, `aster`, and `sigil`), a dedicated `org.nixos.nix-config-tailnet-sshd` LaunchDaemon listens on `127.0.0.1:22022` and publishes port 22 via `tailscale serve --bg --tcp=22 tcp://127.0.0.1:22022` (published automatically on `sigil` with `my.tailnetSsh.autoPublish = true`). On NixOS (`amarna`), `services.openssh` accepts connections only on `tailscale0:22`, with `services.tailscale.useRoutingFeatures = "client"` configured for exit-node compatibility.

Hosts divide into controllers and leaves:

| Host | Role | Outbound fleet SSH aliases | 1Password `agent.toml` keys | Inbound OpenSSH keys |
| --- | --- | --- | --- | --- |
| `hyperion` | Controller (macOS) | All four hosts | `GitHub`, `Fleet SSH` | `Fleet SSH` (+ break-glass) |
| `amarna` | Controller (NixOS) | All four hosts | `GitHub`, `Fleet SSH` | `Fleet SSH` (+ break-glass) |
| `aster` | Leaf workstation (macOS) | None | `GitHub` only | `Fleet SSH` (+ break-glass) |
| `sigil` | Headless leaf (macOS) | None | None (CLI only) | `Fleet SSH` (+ break-glass) |

Only controllers enable `my.ssh.fleetAliases = true` and `my.onePassword.allowFleetSsh = true`. The shared `Fleet SSH` key in `my.identity.fleetSshKeys` authorizes inbound OpenSSH on all four hosts while remaining inaccessible to leaf machines.

### Plane 2: Tern remote (UDP 8376)

The Android phone (`neos`, Google Pixel 11 Pro) never receives TCP 22 OpenSSH access. Interactive sessions from `neos` use Tern remote over Tailscale (`UDP 8376`), which reads writable `0600 ~/.ssh/authorized_keys`. Home Manager activation ensures every public key in `my.identity.phoneTernKeys` is present in `~/.ssh/authorized_keys` without overwriting entries added by `tern remote pair`.

## Git signing and phone approval

### Desk workflow (1Password SSH Agent)

Local commits stay unsigned (`commit.gpgsign = false`) so editors and coding agents never block on biometric prompts. Workstations use `gpg.format = "ssh"` with 1Password's `op-ssh-sign` and stock `/usr/bin/ssh` on macOS (without a duplicate `ssh-agent`).

Before pushing to protected repositories, sign outgoing commits in one tap:

```sh
git sign
git push
```

The `nix-config-git-sign` helper re-signs unpushed commits on the current branch. The global `pre-push` hook scans outgoing commits with `gitleaks` in every repository and requires a strictly trusted `G` signature against `allowed_signers` on `solforged/nix-config` and any repository with `git config nix-config.requireSignedPush true`.

### Phone approval from Android Termux (`neos`)

Agents on headless or remote hosts push unsigned work to a feature branch without holding push credentials for `main`. From Termux on `neos`, approve and sign the branch with `scripts/approve-push`:

```sh
./scripts/approve-push feat/my-change
./scripts/approve-push --dry-run feat/my-change
```

The script checks for a clean working tree, fetches both branches, and verifies strict fast-forward ancestry and linear history. After showing `git log --stat` and confirming, it re-signs the new commits with the phone's dedicated ed25519 key (listed in `my.identity.phoneSigningKeys` and on GitHub), verifies `%G? == G`, and pushes `main`.

### GitHub Rulesets and `sigil` signed pull

Configure a GitHub Ruleset on `solforged/nix-config` (`main`) requiring signed commits, linear history, non-fast-forward protection, and passing CI checks.

On `sigil`, `modules/services/auto-update/` runs `nix-config-auto-update` as a root LaunchDaemon every 30 minutes. It fetches `origin/main`, enforces strict fast-forward progression from the last applied revision, verifies `%G? == G` against the Nix-store-pinned `allowed_signers` file (failing closed when empty), and applies `darwin-rebuild switch`.

## 1Password `Agents` vault and `fnox`

Agent secret access uses a dedicated read-only 1Password Service Account scoped solely to the `Agents` vault, avoiding interactive desktop approval dialogs inside subshells or SSH sessions.

`modules/security/secrets/` merges `[audit]`, `[mcp]` (`exec` and `request_secret`, omitting `get_secret`), and `[providers.op]` (`vault = "Agents"`) into `~/.config/fnox/config.toml` (`0600`) while keeping host-local providers and keys intact. Store `OP_SERVICE_ACCOUNT_TOKEN` once per host under the local age provider (`age-plugin-se` on macOS) with `env = false` so `fnox exec` never exposes the token to child processes:

```sh
fnox set OP_SERVICE_ACCOUNT_TOKEN --provider age-se -g
```

Coding harnesses register `fnox mcp` so agents can run commands with secrets injected and stdout/stderr scrubbed to `[REDACTED]` without reading raw secret values.

## Follow-up at `v1.0`: YubiKey break-glass and `pam_u2f`

During milestones `v0.2` through `v0.5`, `my.identity.yubikeySshKeys` and `my.identity.yubikeyU2fKeys` remain empty by design so evaluation succeeds without hardware keys enrolled yet. Once `v1.0` lands and key rollover begins:

1. Enroll the primary and backup YubiKeys for FIDO2 SSH (`ed25519-sk`) and `pam_u2f` (`pamu2fcfg -n -o pam://nix-config -i pam://nix-config`).
2. Populate `my.identity.yubikeySshKeys` and `my.identity.yubikeyU2fKeys` in `profiles/identity.nix`.
3. Rebuild the fleet so OpenSSH break-glass keys and NixOS `pam_u2f` (`sudo-rs` and `polkit`) activate automatically.
