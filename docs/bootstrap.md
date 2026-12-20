# Bootstrap, cutover, and recovery

This guide covers first-time activation with `./bootstrap`, migrating existing Macs from legacy tooling, post-bootstrap host checks, and shell recovery. For fresh bare-metal NixOS installation with full-disk encryption, see [secure-boot.md](./secure-boot.md).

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

`my.darwin.homebrew.onActivationCleanup` defaults to `"none"`, so first activation never deletes existing Homebrew packages. After verifying the new Nix environment, uninstall any shadowed Homebrew formulae (`btop`, `navi`, `fzf`) or retired casks so Nix binaries win on `PATH`.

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
6. Connect the OKF v0.3 personal wiki (`~/wiki`) to Obsidian Sync via `obsidian-headless` (`ob`), then scaffold any missing starter files:

```sh
ob login
mkdir -p ~/wiki
ob sync-setup --vault "<vault-name>" --path ~/wiki --device-name "$(hostname -s)"
memo init
memo lint
```

Start the continuous sync daemon once linked (`launchctl kickstart -k "gui/$(id -u)/org.nix-community.home.obsidian-sync"` on macOS, or `systemctl --user start obsidian-sync` on NixOS). When opening `~/wiki` in Obsidian desktop, keep Obsidian's built-in Sync plugin disabled for that vault so it does not compete with `ob`, disable `[[Wikilinks]]`, and set **New link format** to **Relative path to file**. On Android, sync through the Obsidian app and point `MEMORY_DIR` in Termux at the vault under `~/storage/shared/`.

On hosts with omp dictation, the sync daemon enables **Sync all other types** (`unsupported` in `ob sync-status --path ~/wiki`) for the [personal dictionary](fleet.md). This includes other non-hidden file types across the vault, not just JSON. Existing attachment selections and folder exclusions stay in effect.

## Updates and rollback

Apply normal configuration changes with `nh`:

```sh
nh darwin switch              # macOS (nix-darwin)
nh os switch                  # NixOS
```

When a change breaks activation or login, recover directly from a shell:

1. Roll back to the previous generation with `sudo darwin-rebuild switch --rollback` on macOS, or `sudo nixos-rebuild switch --rollback` (or pick the previous boot entry) on NixOS.
2. Disable a single module in `hosts/<host>/default.nix` by setting `my.<module>.enable = false;` and switching again.
3. Evaluate a host without switching via `nix eval .#darwinConfigurations.<host>.system.drvPath` or `nix eval .#nixosConfigurations.<host>.config.system.build.toplevel.drvPath`.
4. Before uninstalling `nix-darwin` on macOS, reset the login shell to stock Zsh with `chsh -s /bin/zsh`. To uninstall Determinate Nix completely, run `sudo /nix/nix-installer uninstall`.
