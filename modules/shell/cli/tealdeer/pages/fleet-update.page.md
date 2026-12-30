# fleet-update

> Day-to-day operations from the fleet checkout. See tldr nix-rollback for recovery.

- Preview a switch without activating it:

`nh {{darwin|os}} build`

- Switch this macOS host to the current flake checkout:

`nh darwin switch`

- Switch this NixOS host to the current flake checkout:

`nh os switch`

- Run fast changed-file linters inside the dev shell:

`nix develop --command lint`

- Format all Nix files in the repository:

`nix fmt`

- Update flake inputs and run all flake evaluations, linters and tests before switching:

`nix flake update && nix flake check`

- Initialize a new project dev shell from an offline template:

`nix flake init -t nix-config#{{python|node|bun|rust}}`

- Sign outgoing commits and push after reviewing:

`git sp`

- Inspect the signed-pull daemon on sigil and check for updates:

`sudo launchctl print system/org.nixos.nix-config-auto-update && sudo nix-config-auto-update --check-only`
