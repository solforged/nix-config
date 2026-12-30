{
  host,
  inputs,
  lib,
  ...
}:
let
  numtideSubstituter = "https://cache.numtide.com";
  numtidePublicKey = "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
in
{
  nixpkgs = {
    hostPlatform = host.system;
    config.allowUnfree = true;
    overlays = [ inputs.self.overlays.default ];
  };
}
// lib.optionalAttrs host.isDarwin {
  determinateNix = {
    # Use substituters/trusted-public-keys rather than extra-*; determinateNix
    # renders customSettings alphabetically, so `substituters` would appear
    # after `extra-substituters` and overwrite it.
    customSettings = {
      substituters = [ numtideSubstituter ];
      trusted-public-keys = [ numtidePublicKey ];
    };
    # Setting determinateNix.registry overrides flake-registry to /etc/nix/registry.json,
    # so pin nixpkgs alongside llm-agents and nix-config for offline CLI lookups.
    registry = {
      nixpkgs.flake = inputs.nixpkgs;
      llm-agents.flake = inputs.llm-agents;
      nix-config.flake = inputs.self;
    };
  };
}
// lib.optionalAttrs host.isNixos {
  nix = {
    settings = {
      extra-substituters = [ numtideSubstituter ];
      extra-trusted-public-keys = [ numtidePublicKey ];
    };
    # NixOS already pins nixpkgs via nixpkgs.flake.setFlakeRegistry.
    registry = {
      llm-agents.flake = inputs.llm-agents;
      nix-config.flake = inputs.self;
    };
  };
}
