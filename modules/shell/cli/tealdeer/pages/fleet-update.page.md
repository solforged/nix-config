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

- Build a project's dev shell, which direnv leaves as it is until asked, after reading what changed in the flake:

`nix-direnv-reload`

- Sign outgoing commits and push after reviewing:

`git sp`

- Inspect the signed-pull daemon on sigil and check for updates:

`sudo launchctl print system/org.nixos.nix-config-auto-update && sudo nix-config-auto-update --check-only`

- Compare the revision sigil runs with the one on GitHub:

`ssh sigil /run/current-system/sw/bin/darwin-version --configuration-revision; git ls-remote origin main`

- Read why sigil did not update:

`ssh sigil tail -n 20 /var/log/nix-config-auto-update.log`

- Let sigil update again after main was rewritten (signatures are still checked):

`sudo rm /var/db/nix-config-auto-update/last-applied-rev && sudo nix-config-auto-update`
