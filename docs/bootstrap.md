# Bootstrap, cutover, and recovery

This guide covers first-time activation with `./bootstrap`, migrating existing Macs from legacy tooling, post-bootstrap host checks, and shell recovery. For fresh bare-metal NixOS installation with full-disk encryption, see [secure-boot.md](./secure-boot.md).

## Before starting from a cold store

A machine that already has the flake inputs can hide a missing network or credential dependency. Run `nix flake archive .` from the checkout to fetch the pinned sources while you have access. If you add a private input, make sure a fresh install can fetch it before the first switch configures your login agent.

For recovery media, `nix flake archive --to file:///path/to/recovery-cache .` copies the flake and its input sources to a local binary cache. It does not include all the built packages. Keep the cache on encrypted storage and rehearse the build with the intended access and cache settings before retiring the old machine.

If bootstrap says a declared host is missing, run the corresponding `nix eval` command under [Updates and rollback](#updates-and-rollback) directly. It shows evaluation and input fetch errors that the host probe hides.

## Running bootstrap

Run `./bootstrap` from the root of this repository on the target machine:

```sh
./bootstrap --nix-only        # Stage 0 only: install Determinate Nix on macOS or verify NixOS
./bootstrap --check           # Verify Nix state, host entry, and `nix flake check`
./bootstrap --dry-run         # Build closure (macOS) or run dry-activate (NixOS) without switching
./bootstrap                   # Install Nix if needed and activate the detected host
./bootstrap --host hyperion   # Override hostname detection explicitly
```

On macOS, Stage 0 downloads the signed Determinate Nix installer package, verifies the Developer ID signature (`Developer ID Installer: Determinate Systems, Inc. (X3JQ4VPJZ6)`), and installs it. Stage 1 validates the host name against `hosts/default.nix`, pulls configured binary caches (`cache.numtide.com`) through `NIX_CONFIG`, backs up Determinate's comment-only `/etc/nix/nix.custom.conf` if present, and activates using the flake's locked `nix-darwin` input.

## Migrating an existing Mac

Before cutting an existing Mac (`aster`, `hyperion`, or `sigil`) over from legacy `mise` or manual dotfiles:

1. Keep a second terminal session open until activation and login shell checks finish.
2. Boot out and remove any non-Nix LaunchAgents or LaunchDaemons (`dev.mise.*`, `com.nousresearch.*`, legacy `capslock-f13`) so they cannot collide with `org.nixos.*` services.
3. Remove `~/.gitconfig` if it exists, because Git reads `~/.gitconfig` ahead of Home Manager's `~/.config/git/config`.
4. Preview the build with `./bootstrap --dry-run --host <host>`, then run `./bootstrap --host <host>`.

`my.darwin.homebrew.onActivationCleanup` defaults to `"uninstall"`, so every switch removes Homebrew packages that are not in the Brewfile. Before the first switch, uninstall any shadowed Homebrew formulae (`btop`, `navi`, `fzf`) or retired casks so Nix binaries win on `PATH`. Every switch upgrades the casks that Homebrew lists as outdated, including self-updating ones.

Each switch also sets the macOS update preferences: automatic checks, downloads, and XProtect data on every Mac. A Mac with someone at it (`my.darwin.power.alwaysOn` other than `"all"`) also gets the application firewall with stealth mode and automatic installation of macOS updates and security responses. `sigil` keeps what was set by hand, because nobody is at its console to answer a firewall prompt or to unlock the disk after a restart.

### Headless cutover on `sigil`

On `sigil`, uninstall the legacy `dev.mise.bootstrap-pull` daemon before running `./bootstrap --host sigil`, and keep temporary Screen Sharing or physical console access open until both remote paths verify. After activation:

```sh
sudo launchctl print system/org.nixos.nix-config-tailnet-sshd | grep -E 'state =|pid ='
sudo launchctl print system/org.nixos.nix-config-tailnet-ssh-publish | grep -E 'state =|last exit'
sudo nix-config-auto-update --check-only
```

Verify SSH login from a controller (`ssh sigil`), confirm `tailscale serve status` forwards `tcp:22` to `127.0.0.1:22022`, then disable temporary Screen Sharing.

## Post-bootstrap checklist

After activation finishes, open a fresh login Zsh and verify host-local services and credentials:

1. Confirm Nix binaries resolve on `PATH`: `git`, `fnox`, `nh`, `omp`, `agy`, `ovnfs`, `nvim`, and `jj`.
2. On workstations, sign in to 1Password desktop, enable the SSH agent in Developer settings, and run `ssh-add -L` to confirm `GitHub` (plus `Fleet SSH` on controllers) appears.
3. Sign in to Tailscale (`tailscale status`) and verify Tailscale SSH remains disabled.
4. Set up host-local `fnox` decryption and the `Agents` vault service account:

```sh
# macOS (Secure Enclave):
age-plugin-se keygen -o ~/.config/fnox/age-se.txt --access-control=any-biometry-or-passcode
chmod 600 ~/.config/fnox/age-se.txt
# Add the generated public key under [providers.age-se] in ~/.config/fnox/config.toml, then:
fnox set OP_SERVICE_ACCOUNT_TOKEN --provider age-se --env false -g

# NixOS (local age key on LUKS2 full-disk encryption):
age-keygen -o ~/.config/fnox/age.txt
chmod 600 ~/.config/fnox/age.txt
cat >> ~/.config/fnox/config.toml <<EOF

[providers.age]
type = "age"
key_file = "~/.config/fnox/age.txt"
recipients = ["$(age-keygen -y ~/.config/fnox/age.txt)"]
EOF
fnox set OP_SERVICE_ACCOUNT_TOKEN --provider age --env false -g

fnox doctor
fnox --non-interactive provider test op
```

5. On interactive Macs, grant Accessibility permission in System Settings > Privacy & Security > Accessibility to the store `skhd` binary listed in `~/Library/LaunchAgents/org.nixos.skhd.plist` so the Caps Lock (`F13`) app-summon leader stays running.
6. Connect the personal vault (`~/wiki`) to Obsidian Sync via `obsidian-headless` (`ob`):

```sh
ob login
mkdir -p ~/wiki
ob sync-setup --vault "<vault-name>" --path ~/wiki --device-name "$(hostname -s)"
nota
```

Start the continuous sync daemon once linked (`launchctl kickstart -k "gui/$(id -u)/org.nix-community.home.obsidian-sync"` on macOS, or `systemctl --user start obsidian-sync` on NixOS). When opening `~/wiki` in Obsidian desktop, keep Obsidian's built-in Sync plugin disabled for that vault so it does not compete with `ob`. On Android, sync through the Obsidian app and point `MEMORY_DIR` in Termux at the vault under `~/storage/shared/`.

The sync daemon enables **Sync all other types** (`unsupported` in `ob sync-status --path ~/wiki`) so Nota's append-only JSONL logs and scrubbed session digests under `~/wiki/data/` and the [personal dictionary](fleet.md) under `~/wiki/vocabulary/` sync across hosts without merge conflicts. Each workstation extracts scrubbed local session digests periodically via `nota digest`. On `amarna`, single-writer `nota-render` and `nota-compile` timers render deterministic views and draft OKF v0.3 pages without sync conflicts. Use `/tend` interactively to review `status: draft` pages and promote verified entries to `status: stable`. Existing attachment selections and folder exclusions stay in effect; you can exclude `data` in Obsidian's settings if you want to keep raw JSONL directories out of search and graph views.

`amarna` also installs the [Titulus](https://github.com/solforged/titulus) plugin into `~/wiki/.obsidian/plugins/titulus` on every switch, and Sync carries it to the other devices. Each device has to allow it once:

- **Phone:** in **Settings → Sync**, turn on **Active community plugin list** and **Installed community plugins**. Let it sync, restart Obsidian, then leave **Restricted mode** under **Settings → Community plugins**.
- **Desktop:** leave **Restricted mode** under **Settings → Community plugins**.

An open Obsidian keeps running the old version until it restarts.

## Updates and rollback

Apply normal configuration changes with `nh`:

```sh
nh darwin switch              # macOS (nix-darwin)
nh os switch                  # NixOS
```

A generation rollback restores the system packages and services. Reactivation also restores managed Home Manager links. It does not restore a snapshot of your home directory. The mutable configuration merger preserves local values unless a rule overrides or prunes them. Keep separate backups for user files, credentials and app settings. Check Homebrew installs, downloaded model weights and hardware enrollment separately.

With a working shell, `fleet-doc bootstrap` opens the installed copy of this guide without a checkout. `tldr --no-auto-update nix-rollback` lists generation commands. If the new login shell fails, use your still-open session or start `/bin/zsh -f` on macOS to skip user startup files.

When a change breaks activation or login, recover directly from a shell:

1. Roll back to the previous generation with `sudo darwin-rebuild switch --rollback` on macOS, or `sudo nixos-rebuild switch --rollback` (or pick the previous boot entry) on NixOS.
2. Disable a single module in `hosts/<host>/default.nix` by setting `my.<module>.enable = false;` and switching again.
3. Evaluate a host without switching via `nix eval .#darwinConfigurations.<host>.system.drvPath` or `nix eval .#nixosConfigurations.<host>.config.system.build.toplevel.drvPath`.
4. Before uninstalling `nix-darwin` on macOS, reset the login shell to stock Zsh with `chsh -s /bin/zsh`. To uninstall Determinate Nix completely, run `sudo /nix/nix-installer uninstall`.
