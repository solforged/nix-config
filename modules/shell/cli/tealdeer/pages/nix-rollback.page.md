# nix-rollback

> Keep a second session open until login works. A rollback does not restore files in your home directory, credentials, Homebrew state or model weights.

- Inspect the active system and available generations:

`readlink /run/current-system; sudo nix-env --profile /nix/var/nix/profiles/system --list-generations`

- Roll back one generation on macOS:

`sudo darwin-rebuild switch --rollback`

- Roll back one generation on NixOS (or select an older boot menu entry):

`sudo nixos-rebuild switch --rollback`

- Check the checkout before switching forward again:

`"$NH_FLAKE/bootstrap" --dry-run`

- Review first activation and shell recovery steps:

`fleet-doc bootstrap`
