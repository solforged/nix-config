# Bulla cutover runbook

This runbook moves the fleet from legacy 1Password SSH and signing to Bulla, per-host hardware keys, and `pam_rssh` without locking any machine out. 1Password stays in place for the browser, `op`, and `fnox`.

## 1. Publish `bulla` and deploy Stage 1

1. Push `~/src/bulla` to `github:solforged/bulla`, then replace `bulla.url = "path:/home/admin/src/bulla";` in `flake.nix` with `github:solforged/bulla` and run `nix flake lock --update-input bulla`.

2. Switch all five hosts (`nh os switch` on `amarna` and `nineveh`; `nh darwin switch` on `hyperion`, `aster`, and `sigil`). Stage 1 keeps legacy 1Password active while installing `bulla`, `bulla-se-agent`, `ssh-tpm-agent`, `age-plugin-tpm`, and `nineveh`'s dormant hub services.

## 2. Provision the `nineveh` trust hub

Run these one-time commands on `nineveh`:

```sh
# 1. Create nineveh's TPM2 age identity.
sudo -u bulla age-plugin-tpm --generate \
  --output /var/lib/bulla/keys/tpm-identity.txt
NINEVEH_TPM_RECIPIENT="$(sudo -u bulla age-plugin-tpm --convert /var/lib/bulla/keys/tpm-identity.txt)"

# 2. Generate and seal Bulla's domain-separated Ed25519 keys to nineveh's TPM2
#    plus both YubiKey PIV Slot 82 recovery recipients.
sudo -u bulla bulla init \
  --out-dir /var/lib/bulla/keys \
  --recipient "$NINEVEH_TPM_RECIPIENT" \
  --recipient age1tag1q2xxhz6gm9v3jvk2k4ud94fpa9p0l6rvg6fushf0zcpdcpdmdzgf5a3p3uw \
  --recipient age1tag1qvjk8kdulzd5kxq7sxc2f85zw7lgkfa2v68suxrsfx5k7rpfzc0ry9fudtt

# 3. Start the Bulla hub.
sudo systemctl restart bulla-hub
sudo systemctl status bulla-hub ntfy-sh
```

Copy the two `.key.age` files from `/var/lib/bulla/keys/` into an offline backup (they decrypt with either YubiKey PIV Slot 82 if `nineveh`'s motherboard is ever replaced).

## 3. Enroll passkeys and `ntfy` on `neos`

1. Install the `ntfy` Android app on `neos` (F-Droid or GitHub release, WebSockets transport), add server `http://nineveh.ostrich-rigel.ts.net:2586`, and subscribe to topic `bulla-approvals`.

2. On `nineveh`, mint one single-use enrollment URL per passkey device (`neos`, `hyperion`, `amarna`, `aster`, and both YubiKeys):

   ```sh
   sudo bulla enroll-token
   ```

3. Open each printed `https://nineveh.ostrich-rigel.ts.net:8443/enroll?token=...` link on that device and complete passkey registration.

## 4. Generate per-host hardware SSH and `age` keys

Collect each host's public SSH key and hardware `age` recipient.

On `amarna` (NixOS controller):

```sh
mkdir -p -m 700 ~/.config/age
ssh-tpm-keygen -f ~/.ssh/id_tpm_ecdsa -C "amarna-tpm"
cat ~/.ssh/id_tpm_ecdsa.pub
age-plugin-tpm --generate --output ~/.config/age/tpm-identity.txt
age-plugin-tpm --convert ~/.config/age/tpm-identity.txt
```

On `hyperion` (macOS controller) and `aster` (macOS leaf):

```sh
bulla-se-agent init --comment "$(hostname -s)-se"
age-plugin-se keygen --access-control none -o ~/.config/age/se-identity.txt
age-plugin-se recipients -i ~/.config/age/se-identity.txt
```

On `sigil` (headless Mac Studio) and `nineveh` (NixOS NAS), generate hardware `age` recipients (`age-plugin-se --access-control none` on `sigil`; `age-plugin-tpm` on `nineveh`) for multi-recipient `fnox` secrets.

## 5. Register keys and route SSH and signing through Bulla

1. Add the collected SSH public keys and `age` recipients into `profiles/identity.nix`: `bullaGitSignKey` and `bullaAuthKey` (from Step 2), `fleetControllerKeys` (`amarna` TPM2 and `hyperion` SE), `leafTernKeys` (`aster` SE), and `fleetAgeRecipients` (all five hosts).

2. Register `bullaGitSignKey` on GitHub as a Signing key, and register `amarna` TPM2, `hyperion` SE, `aster` SE, and `bullaAuthKey` (for `sigil`) as Authentication keys.

3. Flip the cutover flags in `profiles/base.nix`:

   - `my.bulla.useForGitSigning = true;`
   - `my.bulla.useForFleetSsh = true;`

## 6. Clean-slate history re-sign and `auto-update` reset

1. Switch your local controller (`amarna` or `hyperion`) so Git uses `bulla-git-sign` and `allowed_signers` trusts `bullaGitSignKey`.

2. Re-sign `nix-config` (and other active repositories) from root in one passkey tap by choosing the 5-minute `(host, git-sign)` lease:

   ```sh
   git sign --root
   ```

3. Temporarily allow force pushes on the GitHub Ruleset for `solforged/nix-config` (`main`), run `git push --force-with-lease origin main`, and re-enable the force-push block immediately.

4. Clear the recorded revision once on each auto-updating host so the next 30-minute tick locks onto the re-signed `main`:

   ```sh
   # macOS (sigil, aster)
   sudo rm -f /var/db/nix-config-auto-update/last-applied-rev
   sudo nix-config-auto-update

   # NixOS (amarna, nineveh)
   sudo rm -f /var/lib/nix-config-auto-update/last-applied-rev
   sudo systemctl start nix-config-auto-update.service
   ```
