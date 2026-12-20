# Fleet architecture

This repository declares four physical machines and one NixOS test VM from a single flake (`flake.nix`). Shared behavior lives in composable profiles under `profiles/`, while hardware and role deltas live under `hosts/<host>/default.nix`.

## Hosts

| Host | Platform | Role | Profiles | Notable host settings |
| --- | --- | --- | --- | --- |
| `hyperion` | `aarch64-darwin` | Primary workstation (controller) | `base`, `workstation`, `personal`, `agents` | `gaming`, `media`, `onePassword.allowFleetSsh`, `ssh.fleetAliases`, casks (`calibre`, `iina`, `tinycast`) |
| `amarna` | `x86_64-linux` | Bare-metal NixOS workstation (controller) | `base`, `workstation`, `personal`, `agents` | `disko.nix`, `linuxPackages_latest`, `nvidia`, `secureBoot`, Hyprland desktop (`monitorScale = 1.25`), Codex CIFS mount, `gaming`, `media`, `kdeconnect` |
| `aster` | `aarch64-darwin` | Secondary laptop (leaf) | `base`, `workstation`, `personal`, `agents` | `media`; `onePassword.allowFleetSsh = false` and `ssh.fleetAliases = false` |
| `sigil` | `aarch64-darwin` | Headless Mac Studio (leaf) | `base`, `headless`, `personal`, `agents` | `tailnetSsh.autoPublish = true`, `autoUpdate.enable = true`, `ssh.fleetAliases = false` |
| `vm-linux` | `aarch64-linux` | Local and CI test VM | `base` | `fonts.enable = false`, `tailscale.mode = "daemon"` |

`hosts/default.nix` is the single inventory read by `lib/mkSystem.nix`. Every host entry declares `platform`, `system`, `user`, `stateVersion`, and `homeStateVersion`, and `lib/mkSystem.nix` validates those fields at evaluation time.

## Profiles

Each profile sets defaults with `lib.mkDefault` so any host can override individual modules cleanly:

| Profile | Purpose |
| --- | --- |
| `profiles/identity.nix` | Imported automatically by `lib/mkSystem.nix`; holds user metadata, Git signing keys, `neos` keys, `Fleet SSH`, and YubiKey registrations |
| `profiles/base.nix` | Core shell and tooling (`cli`, `fnox`, `fonts`, `git`, `neovim`, `nh`, `ssh`, `sudo`, `tailnetSsh`, `zsh`) |
| `profiles/workstation.nix` | Interactive desktop stack (`ghostty`, `tern`, `onePassword` desktop and SSH agent, `tailscale`, `workstationApps`, `yubikey`, plus `darwin.{desktop,dock,homebrew}` on macOS) |
| `profiles/headless.nix` | Always-on server defaults (`onePassword` CLI only, `tailscale.mode = "daemon"`, macOS headless power settings) |
| `profiles/agents.nix` | Coding agent stack (`my.ai.enable`: `omp`, `agy`, `claude-code`, `ovnfs`, `memo`, shared `AGENTS.md`, skills, hooks, Vale post-edit lint, `fnox` MCP) |
| `profiles/personal.nix` | Personal apps (`workstationApps.personal`) and signed-push enforcement (`git.requireSignedPush`) |

## Module layout and conventions

Modules are grouped by domain under `modules/`:

```text
modules/
├── base/         # nixpkgs overlay, Home Manager wiring, nh, theme, fonts
├── shell/        # cli (jj, lazygit, tealdeer, navi, hk, uv), git, ssh, zsh
├── editors/      # neovim (colocated LazyVim Lua tree)
├── ai/           # AGENTS.md, hooks, skills, vale, antigravity, claude-code, memory, omp, ovnfs
├── apps/         # ghostty, tern, workstation, media, gaming
├── security/     # 1password, secrets (fnox + age-se), sudo, yubikey
├── services/     # tailscale, tailnet-ssh, auto-update
└── system/
    ├── darwin/   # base, homebrew, desktop (skhd + CapsLock-F13), dock, headless
    └── nixos/    # base, hardening, nas, nvidia, secure-boot, workstation (Hyprland)
```

Custom options live under `options.my.*`, keeping native configuration files colocated beside each module's `default.nix`. When a tool also writes runtime state to its own config file (such as `fnox`, `omp`, `agy`, `claude-code`, or `tern`), `lib/mkMutableConfig.nix` performs a three-layer merge of Nix defaults, existing host-local settings, and authoritative Nix overrides during Home Manager activation.

## Overlay packages and project templates

`pkgs/default.nix` exposes `overlays.default`, applied to every host in `modules/base/nixpkgs.nix`:

| Package | Source | Notes |
| --- | --- | --- |
| `nix-config-fnox` | Prebuilt `jdx/fnox` release tarball (`pkgs/fnox.nix`) | Static musl binaries on Linux; brings `[audit]`, named `age-se` recipients, and MCP `request_secret` |
| `nix-config-ovnfs` | Prebuilt `stencil-hq/ovnfs` release tarball (`pkgs/ovnfs.nix`) | Copy-on-write checkouts for agent worktrees |
| `nix-config-tern` | Local `requireFile` tarball (`pkgs/tern.nix`, `x86_64-linux` only) | macOS uses self-updating `/Applications/Tern.app` |
| `nix-config-vale` | `lib/vale.nix` | Vale wrapped with the repository's `LLMTics` style bundle |

Project toolchains stay out of global host packages. New repositories initialize standalone devShells from `templates/{python,node,bun,rust}` via `nix flake init -t nix-config#<template>` and enter them with `direnv`.

## Routine maintenance

Update inputs and verify every host before switching:

```sh
nix flake update
direnv exec . lint
nix flake check
```

Apply verified changes locally with `nh darwin switch` on macOS or `nh os switch` on NixOS. Push signed commits to `main` (`git sign && git push`) so `sigil` pulls and applies the same revision automatically.
