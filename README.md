# nix-config

Declarative macOS (`nix-darwin`) and NixOS fleet configuration for `amarna`, `aster`, `hyperion`, `nineveh`, `sigil`, and the `vm-linux` test host.

## Repository layout

```text
.
├── bootstrap                 # Stage 0 Nix install and first host activation
├── flake.nix                 # Fleet entry point, dev shell, formatter, and checks
├── docs/                     # Fleet architecture, bootstrap, signing, and Secure Boot guides
├── hosts/                    # Per-host declarations and hardware files
├── profiles/                 # Composable host traits (identity, base, workstation, ...)
├── modules/                  # Domain-oriented modules (base, system/{darwin,nixos}, ...)
├── lib/                      # Host builder, dev checks, provisioning, and helpers
├── pkgs/                     # Overlay entry point and local packages
├── scripts/                  # Operational scripts (phone push approval)
├── styles/                   # Vale LLMTics prose style rules and fixtures
└── templates/                # Standalone project devShell templates (python, node, bun, rust)
```

## Usage

Preview or activate from the checkout on the target host:

```sh
./bootstrap --nix-only        # Install Determinate Nix on macOS (or verify NixOS) without activating
./bootstrap --check           # Verify Nix, host entry, and flake checks
./bootstrap --dry-run         # Preview activation without switching
./bootstrap                   # Install Determinate Nix on macOS if needed and switch
./bootstrap --host hyperion   # Override hostname detection
```

After bootstrap, apply updates with `nh` (`nh darwin switch` on macOS or `nh os switch` on NixOS), and verify changes locally before pushing:

```sh
nix flake check               # Evaluate all six hosts and run linters and tests
nix fmt                       # Format Nix files
nix develop                   # Enter the dev shell (includes the lint and check-hosts helpers)
```

## Documentation

After switching, `fleet-doc` opens the installed handbook. Use `fleet-doc bootstrap` for recovery, `ns --fleet` to search the two local option indexes, or `ns` to include upstream packages, functions and options. Press Alt-T at an empty Zsh prompt for offline emergency help. On workstations tap Caps Lock, then `?` for app shortcuts.

From the checkout, `nix build .#fleet-manual` writes the guides and both `my.*` references (Markdown and JSON) under `result/share/doc/nix-config/`. See [Reading and changing the fleet](./docs/reading.md) (`fleet-doc reading`) for the REPL and editor workflow.

- [docs/fleet.md](./docs/fleet.md): Host matrix, profile composition, module layout, and overlay packages.
- [docs/bootstrap.md](./docs/bootstrap.md): Host cutover, post-bootstrap checks, updates, and rollback.
- [docs/signing.md](./docs/signing.md): Two-plane SSH access, Git signing, phone approval, and `fnox`.
- [docs/secure-boot.md](./docs/secure-boot.md): Bare-metal NixOS provisioning, LUKS2, Lanzaboote, and TPM2 unlock.
- [docs/nineveh.md](./docs/nineveh.md): Minisforum N5 Pro NAS firmware setup, ZFS data pool, and post-install checks.
