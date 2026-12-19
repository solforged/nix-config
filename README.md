# nix-config

Declarative macOS (`nix-darwin`) and NixOS fleet configuration for `amarna`, `aster`, `hyperion`, `sigil`, and the `vm-linux` test host.

## Repository layout

```text
.
├── bootstrap                 # Stage 0 Nix install and first host activation
├── flake.nix                 # Fleet entry point, dev shell, formatter, and checks
├── hosts/                    # Per-host declarations and hardware files
├── profiles/                 # Composable host traits (identity, base, workstation, ...)
├── modules/                  # Domain-oriented modules (base, system/{darwin,nixos}, ...)
├── lib/                      # Host builder, dev checks, Vale wrapper, and helpers
├── pkgs/                     # Overlay entry point and local packages
└── styles/                   # Vale LLMTics prose style rules and fixtures
```

## Bootstrap and switch

Preview or activate from the checkout on the target host:

```sh
./bootstrap --nix-only        # Install Determinate Nix on macOS (or verify Nix on NixOS) without activating
./bootstrap --check           # Verify Nix, host entry, and flake checks
./bootstrap --dry-run         # Preview activation without switching
./bootstrap                   # Install Determinate Nix on macOS if needed and switch
./bootstrap --host hyperion   # Override hostname detection
```

After bootstrap, apply updates with `nh`:

```sh
nh darwin switch              # macOS (nix-darwin)
nh os switch                  # NixOS
```

## Development

```sh
nix flake check               # Evaluate all five hosts and run linters and tests
nix fmt                       # Format Nix files
nix develop                   # Enter the dev shell (includes the local lint helper)
```

## Manual recovery without AI tools

Every option lives under `options.my.*`, and each module keeps native config files beside its `default.nix`. When a change breaks activation or login, recover directly from a shell:

1. Roll back to the previous generation: `sudo darwin-rebuild switch --rollback` on macOS, or `sudo nixos-rebuild switch --rollback` (or pick the previous boot menu entry) on NixOS.
2. Disable a single module in `hosts/<host>/default.nix` by setting `my.<module>.enable = false;` and re-running `nh darwin switch` or `nh os switch`.
3. Evaluate a host without switching via `nix eval .#darwinConfigurations.<host>.system.drvPath` or `nix eval .#nixosConfigurations.<host>.config.system.build.toplevel.drvPath`.
4. Before uninstalling `nix-darwin` on macOS, switch the login shell back to stock Zsh with `chsh -s /bin/zsh`.
