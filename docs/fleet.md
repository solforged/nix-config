# Fleet architecture

This repository declares five physical machines and one NixOS test VM from a single flake (`flake.nix`). Shared behavior lives in composable profiles under `profiles/`, while hardware and role deltas live under `hosts/<host>/default.nix`.

See [Reading and changing the fleet](./reading.md) (`fleet-doc reading`) for the editing guide, REPL walkthrough, option search, Neovim keys and desktop shortcut help.

## Hosts

| Host | Platform | Role | Profiles | Notable host settings |
| --- | --- | --- | --- | --- |
| `hyperion` | `aarch64-darwin` | Primary workstation (controller) | `base`, `workstation`, `personal`, `agents` | `ai.hermes`, `gaming`, `media`, `onePassword.allowFleetSsh`, `ssh.fleetAliases`, casks (`calibre`, `iina`, `tinycast`) |
| `amarna` | `x86_64-linux` | Bare-metal NixOS workstation (controller) | `base`, `workstation`, `personal`, `agents` | `autoUpdate.enable = true`, `disko.nix`, `linuxPackages_latest`, `nvidia`, `secureBoot`, Hyprland desktop (`shell = "solforge"`, `monitorScale = 1.25`), nineveh CIFS mount, `ai.hermes`, `ai.insights.lessons` (nightly trial rules and skills), `gaming`, `media`, `kdeconnect` |
| `nineveh` | `x86_64-linux` | Headless NixOS NAS (Minisforum N5 Pro) | `base`, `headless` | `disko.nix`, ZFS data pool `tank`, Samba `data` share, `secureBoot`, `rasdaemon`, `tern`, `ai.hermes.gateway` (MicroVM), `autoUpdate.enable = true`, default LTS kernel for ZFS |
| `aster` | `aarch64-darwin` | Secondary laptop (leaf) | `base`, `workstation`, `personal`, `agents` | `autoUpdate.enable = true`, `darwin.power.alwaysOn = "ac"`, `media`; `onePassword.allowFleetSsh = false` and `ssh.fleetAliases = false` |
| `sigil` | `aarch64-darwin` | Headless Mac Studio (leaf) | `base`, `headless`, `personal`, `agents` | `tailnetSsh.autoPublish = true`, `autoUpdate.enable = true`, `ssh.fleetAliases = false` |
| `vm-linux` | `aarch64-linux` | Local and CI test VM | `base` | `fonts.enable = false`, `tailscale.mode = "daemon"` |

`hosts/default.nix` is the single inventory read by `flake.nix`. Every host entry declares `platform`, `system`, `user`, `stateVersion`, and `homeStateVersion`. `lib/mkHost.nix` validates every entry at evaluation time, before `lib/mkSystem.nix` builds it, so a malformed host fails evaluation instead of disappearing from the outputs.

## Profiles

Each profile sets defaults with `lib.mkDefault` so any host can override individual modules cleanly:

| Profile | Purpose |
| --- | --- |
| `profiles/identity.nix` | Imported automatically by `lib/mkSystem.nix`; holds user metadata, Git signing keys, `neos` keys, `Fleet SSH`, and YubiKey registrations |
| `profiles/base.nix` | Core shell and tooling (`cli`, `fnox`, `fonts`, `git`, `neovim`, `nh`, `ssh`, `sudo`, `tailnetSsh`, `zsh`) |
| `profiles/workstation.nix` | Interactive desktop stack (`tern`, `onePassword` desktop and SSH agent, `periplus`, `tailscale`, `workstationApps`, `yubikey`, plus `darwin.{desktop,dock,homebrew}` on macOS) |
| `profiles/headless.nix` | Always-on server defaults (`onePassword` CLI only, `tailscale.mode = "daemon"`, macOS always-on power settings) |
| `profiles/agents.nix` | Coding agent stack (`my.ai.enable`: `omp`, `agy`, `claude-code`, `ovnfs`, `nota`, shared `AGENTS.md`, skills, hooks, `/insights`, Vale post-edit lint, `fnox` MCP) |
| `profiles/personal.nix` | Personal apps (`workstationApps.personal`), signed-push enforcement (`git.requireSignedPush`), and the commit-message hook (`git.commitMessageHook`) |

## Module layout and conventions

Modules are grouped by domain under `modules/`:

```text
modules/
├── base/         # nixpkgs overlay, Home Manager wiring, nh, theme, fonts
├── shell/        # cli (jj, lazygit, tealdeer, navi, hk, uv), git, ssh, zsh
├── editors/      # Neovim (Home Manager plugins and grammars, native init.lua)
├── ai/           # AGENTS.md, hooks, skills, vale, antigravity, claude-code, hermes, memory, omp, ovnfs, pi
├── apps/         # periplus, tern, workstation, media, gaming, summon
├── security/     # 1password, secrets (fnox + age-se), sudo, yubikey
├── services/     # tailscale, tailnet-ssh, auto-update
└── system/
    ├── darwin/   # base, homebrew, desktop (skhd + CapsLock-F13), dock, launchd, power, wallpaper
    └── nixos/    # base, hardening, nas, nvidia, secure-boot, workstation (Hyprland)
```

Custom options live under `options.my.*`, keeping native configuration files colocated beside each module's `default.nix`. Modules are nix-darwin or NixOS modules that reach the primary user's Home Manager configuration through the `hm` alias from `modules/base/home-manager.nix`: write `hm.programs.git = …` and read `config.hm.xdg.configHome` instead of spelling out `home-manager.users.${host.user}`. When a tool also writes runtime state to its own config file (such as `fnox`, `omp`, `agy`, `claude-code`, or `tern`), `lib/mkMutableConfig.nix` performs a three-layer merge of Nix defaults, existing host-local settings, and authoritative Nix overrides during Home Manager activation.

## Hermes Agent

Hermes runs in a lean hybrid topology:

- **`nineveh`** hosts the sole always-on gateway (`my.ai.hermes.gateway.enable = true`) inside an isolated NixOS `microvm.nix` (`cloud-hypervisor`) guest and publishes its Webapp and remote API over Tailscale Services at `https://hermes.ostrich-rigel.ts.net`. See [nineveh.md](./nineveh.md#hermes-gateway) for VM isolation, egress routing, and enrollment.
- **`hyperion` and `amarna`** enable `my.ai.hermes.enable` and `my.ai.hermes.desktop.enable` without a local background gateway daemon. Launch Desktop from `/Applications/Nix Apps/Hermes.app` (macOS), `hermes-desktop` (NixOS, wrapped with `--password-store=gnome-libsecret`), or `CapsLock h`.
- **`neos`** connects to `https://hermes.ostrich-rigel.ts.net` over Tailscale using the Hermes Android app or a mobile browser. The gateway guest installs and enables the official `hermes-mobile-app-connector` plugin for push notifications and paired device access.

Both server and client packages default to trimmed extras (`mcp`, `exa`, `firecrawl`, `parallel-web`, `ddgs`). On workstations, `~/.hermes` is excluded from `temenos` and Claude Code via `modules/ai/sandbox/policy.nix`.

In Hermes Desktop on `hyperion` and `amarna`, add `https://hermes.ostrich-rigel.ts.net` under **Settings -> Gateways -> Add Remote Gateway** and promote it to primary. Once a remote gateway is primary, Desktop connects directly without spawning a local daemon, while local CLI (`hermes`) and local Desktop sessions remain available on demand.

### Nota as Hermes memory

`my.ai.hermes.nota.enable` makes Nota the only memory of a local Hermes: it links the plugin into `~/.hermes/plugins/nota`, turns off the built-in `MEMORY.md` and `USER.md`, and requires `my.ai.memory.enable`. Only `amarna` enables it so far. The gateway has its own option; see [nineveh.md](./nineveh.md#gateway-memory). Restart Hermes after switching, and run `hermes memory status` to check that `nota` is active.

Hermes picks out facts about you when a chat goes quiet or ends. `nota fact` lists them, and `/tend` reviews them into `user.md`. Update Nota on every host before turning this on, because older builds print a warning for each fact they can't read. To choose the model that finds facts, set `auxiliary.nota_facts` in `~/.hermes/config.yaml`.

Set the option to `false` and switch to give Hermes its built-in memory back. A plain `--rollback` leaves the memory settings in `config.yaml`, so Hermes would run without any memory until you switch again.

### Enroll a provider from 1Password

No provider or service account is configured by the switch. Use a dedicated read-only service account with access only to a Hermes-only vault (never the `Agents` vault used by `fnox`). Store its token as `OP_SERVICE_ACCOUNT_TOKEN` in `/etc/nix-config/hermes-op.env` (mode `0600`) on `nineveh` and `~/.hermes/.op.env` (mode `0600`) on workstations. Keep those token files out of Git and the Nix configuration.

Run `hermes auth add nous` separately on each host that uses Nous Portal (`nineveh`, `hyperion`, `amarna`, and `omp`). Nous Portal refresh tokens are single-use and rotate, so copying `auth.json` across hosts revokes the shared grant.

On a workstation, substitute the provider’s environment variable and `op://` reference (on `nineveh`, prefix the same commands with `sudo hermes-vm`):

```sh
hermes secrets onepassword set PROVIDER_API_KEY 'op://vault/item/field'
hermes config set secrets.onepassword.enabled true
hermes secrets onepassword sync
hermes model
```

`sync` without `--apply` checks resolution without printing the keys. Hermes does not cache resolved keys on disk (`cache_ttl_seconds = 0`), and the managed config keeps `security.redact_secrets = true` and `vault.onepassword.enabled = false`. On `amarna`, if NVIDIA 580+ triggers Electron’s SwiftShader fallback under Hyprland, set `HERMES_DESKTOP_NVIDIA_SWIFTSHADER=0` to force hardware GL.

## Pi and Pi Roam

Both are off by default; `hyperion` enables both. `my.ai.pi.enable` installs the `pi` command and, on each switch, links the extensions from `~/src/pi-mono` into `~/.pi/agent`. The links point at the checkout, so after an edit run `/reload` in Pi. Run `node scripts/install.ts --with <name>` there to add an opt-in extension. Sign in with `/login`.

`my.ai.pi.roam.enable` installs the Pi Roam app (macOS 26 or later, Apple silicon; launch with `CapsLock p`). Roam does not load Pi's extensions: it has its own plugins, sign-in, and configuration in `~/.config/pi`. `my.ai.pi.roam.agentFiles.enable` is on by default through `profiles/agents.nix`, so every agent host gets `~/.config/pi/{AGENTS.md,skills,prompts,mcp.json}` for remote SSH sessions. Pi Roam's data and vault-key directories (`~/Library/Application Support/Pi/pis` on macOS, `~/.local/share/pi/pis` on Linux) are excluded from `temenos` and Claude Code via `modules/ai/sandbox/policy.nix`.

## Local models in omp

Set `my.ai.local.parakeet.enable` and `my.ai.local.glimmer.enable` independently in `hosts/<host>/default.nix`. Both default to off. `amarna` enables both; `hyperion` and `aster` enable only dictation. `sigil` and `vm-linux` enable neither.

Switching installs the controls, not the weights. On a connection you want to use for downloads:

```sh
models status            # offline, including disabled models
models pull parakeet     # English dictation
models pull glimmer      # Glimmer 1.5 Uncensored GGUF via llama.cpp
models pull              # all models enabled on this machine
models remove glimmer    # asks before removing weights
```

Disabling a model removes its omp integration but keeps its files. The `models` command remains on hosts with omp. Glimmer needs an x86_64 NVIDIA Linux host; elsewhere `models status` reports it as not supported. Close sessions using a model before removing it. Removing Parakeet keeps the shared speech runtime, voice detector, and Phonon.

### Dictate and edit

`models pull parakeet` runs omp's speech setup (about 650 MB for Parakeet v2, 68 MB for Phonon, plus runtime files). It doesn't turn on spoken replies. Start a new session or run `/dictation` to check readiness. The microphone stays off if the required files are missing or the selected dictation role isn't Parakeet. This check runs at session start, not on every recording. If files disappear mid-session, omp can download them again.

Hold Space or click the Tern microphone to dictate. The live preview is raw. When recording stops, cleanup applies once to the new speech, leaving surrounding text alone. Nothing sends automatically. If you edit the draft during recording or an omp update breaks the integration, use `Ctrl+Alt+V` for manual cleanup. Recognition and cleanup are local. Sending the draft still uses the selected chat model.

| Shortcut | Action |
| --- | --- |
| `Ctrl+Alt+V` | Clean the whole draft, including typed prose, without sending |
| `Ctrl+Alt+D` | Teach a heard phrase and its spelling, then correct matches without restyling the draft |
| `Ctrl+Alt+U` | Restore the previous draft if you haven't edited it since. Learned spellings stay saved |

Cleanup removes “um” and “uh”, lowercases ordinary sentence openings, and drops paragraph-final periods. It leaves URLs and backtick code alone and skips slash and shell commands. Say “new line”, “new paragraph”, or “insert” followed by “semicolon”, “colon”, “comma”, “period”, or “question mark”. For Markdown, say “start code” and “end code”, or “start emphasis” and “end emphasis”.

Shared spellings include `Nix`, `omp`, and `Tern`. Teach specific mishearings like “oh em pee” → `omp` or “in turn” → `in Tern` rather than replacing every “turn”. Longer phrases win.

`Ctrl+Alt+D` saves personal pairs in `$MEMORY_DIR/vocabulary/dictation.json` (`~/wiki/vocabulary/dictation.json` by default). Edit that file to change or remove entries. Once [wiki sync](bootstrap.md) delivers a change, the next recording uses it without a restart. You can teach offline, but edits on two machines before they sync can conflict.

The first switch moves `~/.omp/agent/dictation.json` into the wiki if the destination doesn't exist. If both files exist, merge the old pairs into the wiki file by hand and remove the old file.

### Chat with Glimmer

Select **Muse Glimmer 1.5 Uncensored** in `/model`. Each session starts its own loopback server on demand and stops it on exit. Concurrent sessions can each use substantial memory. If startup fails, check `models status` and run `models pull glimmer` to prepare the weights.

The main Glimmer conversation has no automatic cloud retry. Other models keep their normal retry policies. Configured helpers such as titles, summaries, and subagents can still send content to cloud providers. This is not an offline session.

For a session where only Glimmer runs, use `og`. It starts the `glimmer-uncensored` preset, which points every model role, including `tiny` used for session titles, at `llama-glimmer/glimmer_1_5_uncensored` (speech stays on the local Phonon model), sets it as `--model` (a preset alone does not switch the main model), and adds `--net=off`, `--github=off`, `--no-memory`, `--offline`, `--no-judge`, and `--no-spotlight`. In a temenos session the guest has no egress at all: the host bridge still serves the on-device model under `net=off`, and no cloud provider is reachable. Requires `my.ai.local.glimmer.enable` (amarna only).

## Keyboard navigation in Brave

`my.periplus` builds the periplus extension with the settings in this repository and loads it into Brave. The defaults are in `src/config.ts` of the [periplus](https://github.com/solforged/periplus) repository. `settings` changes single entries, and null removes one:

```nix
my.periplus.settings = {
  scrollStep = 80;
  sites = {
    "https://bank.example/*" = "off";
    "https://mail.example/*".pageKeys = "x";
  };
  keymap.q = "tabClose";
};
```

A site is `"off"`, or has `pageKeys`: its own shortcuts then come first, and those keys always go to it. A misspelled setting or command fails the build.

Every switch installs the extension in `~/.local/share/periplus`. Set up each machine once: open `brave://extensions` and turn on **Developer mode**. On macOS, also choose **Load unpacked**, press `Cmd+Shift+G`, and enter that path. On NixOS, Brave loads it by itself.

After later switches, the running extension loads the new files the next time it opens a tab or the omnibar, for example. Keep **Developer mode** on: without it, Brave turns the extension off at that moment.

## Overlay packages and project templates

`pkgs/default.nix` exposes `overlays.default`, applied to every host in `modules/base/nixpkgs.nix`:

| Package | Source | Notes |
| --- | --- | --- |
| `nix-config-fnox` | Prebuilt `jdx/fnox` release tarball (`pkgs/fnox.nix`) | Static musl binaries on Linux; brings `[audit]`, named `age-se` recipients, and MCP `request_secret` |
| `nix-config-ovnfs` | Prebuilt `stencil-hq/ovnfs` release tarball (`pkgs/ovnfs.nix`) | Copy-on-write checkouts for agent worktrees |
| `nix-config-tern` | Prebuilt `stencil-hq/tern` release archives (`pkgs/tern.nix`) | Installs `tern` on NixOS (macOS uses the `stencil-tern` Homebrew cask for self-updates) |
| `nix-config-vale` | `lib/vale.nix` | Vale wrapped with the repository's `LLMTics` style bundle |

On hosts with `my.ai.sandbox.enable`, Tern gets the `temenos` plugin. Its palette command **New sandboxed tab** opens a shell inside the sandbox, in the focused tab's directory. When Tern restarts or reopens a closed tab, sandboxed shells and `omp` chats come back with the memory and network access they had.

Session programs and dotfiles come from `hosts/temenos`; changes reach new sessions after a switch. A session sees only its project until you `/add-dir` another.

GitHub tokens stay on the host: `~/.config/git/github-readonly-token`, or `gh`'s own, for all your repositories, after `/temenos github rw`.

Project toolchains stay out of global host packages. New repositories initialize standalone devShells from `templates/{python,node,bun,rust}` via `nix flake init -t nix-config#<template>` and enter them with `direnv`.

## Routine maintenance

A weekly workflow proposes input updates; see [signing](./signing.md). To update by hand, verify every host before switching:

```sh
nix flake update
direnv exec . lint
direnv exec . check-hosts   # Evaluate every host; list the inputs that moved
nix flake check
```

Apply verified changes locally with `nh darwin switch` on macOS or `nh os switch` on NixOS. Push signed commits to `main` (`git sign && git push`) so the hosts with `autoUpdate.enable` apply the same revision.
