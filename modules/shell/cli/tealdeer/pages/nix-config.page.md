# nix-config

> Declarative macOS (`hyperion`, `aster`, `sigil`) and NixOS (`amarna`) fleet flake.
> More information: <https://github.com/solforged/nix-config>.

- Switch this macOS host to the current flake checkout:

`nh darwin switch`

- Switch this NixOS host to the current flake checkout:

`nh os switch`

- Preview a macOS switch without activating:

`nh darwin build`

- Run all flake evaluations, linters, and sandboxed tests:

`nix flake check`

- Run fast changed-files linters inside the dev shell:

`nix develop --command lint`

- Format all Nix files in the repository:

`nix fmt`

- Update flake inputs and rebuild:

`nix flake update && nh darwin switch`

- Initialize a new project dev shell from an offline template (`python`, `node`, `bun`, `rust`):

`nix flake init -t nix-config#{{python}}`

- Sign outgoing commits and push (required for `sigil` signed-pull verification):

`git sp`

- Check or trigger the signed-pull auto-update daemon on `sigil`:

`sudo launchctl print system/org.nixos.nix-config-auto-update && sudo nix-config-auto-update --check-only`
