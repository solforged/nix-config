# Reading and changing the fleet

Start at `hosts/default.nix` for the inventory. `lib/mkHost.nix` checks each record and derives paths and platform flags. `lib/mkSystem.nix` combines the platform modules, identity and host declarations. A host imports profiles, which set defaults for individual features.

For example, `profiles/base.nix` sets `my.fonts.enable = lib.mkDefault true`. Both Linux hosts import it. `hosts/vm-linux/default.nix` sets `my.fonts.enable = false`, which wins over the default. `modules/base/fonts.nix` declares the option and uses `lib.mkIf` to install the fonts only when enabled.

| To change | Start with |
| --- | --- |
| One machine | `hosts/<host>/default.nix` |
| All workstations | `profiles/workstation.nix` |
| Shell tools and offline help | `modules/shell/cli/` |
| Theme or fonts | `modules/base/theme.nix` |
| App shortcuts on both desktops | `modules/apps/summon/default.nix` |
| Agent settings | `modules/ai/<agent>/` and the merge rules in `lib/mkMutableConfig.nix` |
| A new project's development environment | `templates/` |

## Inspect a setting

Run `nix-inspect -p "$NH_FLAKE"` to browse the checkout. Choose **Root** with `j` and enter it with `l`. Press `.` to enter a path, `/` to search, `s` to bookmark and `q` to quit. Try `darwinConfigurations.hyperion.config.my` or `nixosConfigurations.amarna.options.my`.

For a repeatable comparison, run `nix repl .` at the checkout root and enter:

```nix
hosts = darwinConfigurations // nixosConfigurations
:p builtins.mapAttrs (_: h: h.config.my.fonts.enable) hosts
o = hosts.vm-linux.options.my.fonts.enable
o.value
o.default
o.declarations
:p o.definitionsWithLocations
o.highestPrio
```

`config` contains merged values. `options` records the declaration, type, description and definitions that survived priority resolution. `o.default` is the declaration's default, which can differ from the profile default. Change `vm-linux` to `amarna` to compare the source of the winning definition. Use `:r` to reload or `:q` to quit.

`nix repl nix-config` reads the flake pinned by the installed generation instead of the checkout. Neither command inspects mutable files on disk. Ctrl-G in Zsh opens navi with recipes under `nix-config`.

## Search and read offline

`ns --fleet` searches only the installed `my.*` declarations, even on first use without a network. Type a search or pass one, for example `ns --fleet my.tern`. Read the preview, press Enter to print the selection or Escape to quit. `ns` also searches Nixpkgs, NixOS, nix-darwin, Home Manager and Noogle. Their indexes download on demand and may differ from the flake pins.

`fleet-doc` opens the host and profile guide. Use `fleet-doc reading` for this walkthrough. Other topics are `bootstrap`, `signing`, `secure-boot`, `darwin` and `nixos`. The last two are option references generated from Hyperion and Amarna. They show declared defaults, not a host's overrides. To preview the next manual before switching, build `nix build .#fleet-manual` and open `result/share/doc/nix-config/`.

Press Alt-T at an empty Zsh prompt for `emergency`, or type a command and press Alt-T for its offline help. Try `tldr --no-auto-update nix-config` for the page index. On a workstation tap Caps Lock or F13, then `?` for this host's shortcuts (`tldr --no-auto-update summon`). On Hyprland press the second key within one second.

## Read Nix in Neovim

Open `nvim` from the repository's dev shell so `nixd` and `nixfmt` are on PATH. `:checkhealth vim.lsp` shows the attached server. In a fleet checkout, completion covers `my.*`, `hm.*` and both platforms. Other flakes keep their own settings. New files must be tracked by Git before the flake can see them.

| Keys | Action |
| --- | --- |
| `K` in normal mode | Read hover documentation |
| Ctrl-X Ctrl-O in insert mode | Complete a name |
| Space `cf` | Format the buffer with nixfmt |
| Space `fd` or Space `fs` | Pick a diagnostic or a document symbol |
| `]t` or `[t` | Navigate Treesitter nodes |
| `]k` or `[k` | Jump to the next or previous comment |

Treesitter Context keeps enclosing bindings visible. The `mini.nvim` modules add scope guides, bracket navigation and text objects such as `iB` for the buffer.
