# nix-config

> Look up the installed fleet configuration without a checkout. Use Alt-T on an empty prompt for emergency help.

- Read the host matrix or the walkthrough for editing and inspecting the fleet:

`fleet-doc {{fleet|reading}}`

- Read the bootstrap, signing or Secure Boot runbook:

`fleet-doc {{bootstrap|signing|secure-boot}}`

- Read the generated option reference for one platform:

`fleet-doc {{darwin|nixos}}`

- Search the installed option declarations without fetching upstream indexes:

`ns --fleet {{my.tern}}`

- Browse the checkout, including changes since the last switch:

`nix-inspect -p "$NH_FLAKE"`

- Open the REPL on the configuration pinned at activation:

`nix repl nix-config`

- Look up desktop shortcuts, maintenance or recovery procedures:

`tldr --no-auto-update {{summon|fleet-update|nix-rollback|fleet-ssh|fleet-signing|temenos|models}}`
