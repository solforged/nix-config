{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai.local;
  inherit (config.my.ai) omp;
  enabled = lib.attrNames (
    lib.filterAttrs (_: model: model.enable) {
      inherit (cfg) parakeet glimmer;
    }
  );
  # llama.nix builds llama.cpp with CUDA, which does not evaluate on macOS.
  supportsGlimmer = host.system == "x86_64-linux" && config.my.nixos.nvidia.enable;
  llama = import ./llama.nix { inherit pkgs; };
  models = pkgs.writeShellApplication {
    name = "models";
    runtimeInputs = [
      pkgs.nodejs
    ]
    ++ lib.optional supportsGlimmer llama
    ++ lib.optional (omp.package != null) omp.package;
    text = ''
      export NIX_CONFIG_MODELS=${lib.escapeShellArg (lib.concatStringsSep " " enabled)}
      exec node ${./.}/models.mjs "$@"
    '';
  };
in
{
  options.my.ai.local = {
    parakeet.enable = lib.mkEnableOption "local English dictation and draft editing in omp";
    glimmer.enable = lib.mkEnableOption "Muse Glimmer 1.5 Uncensored GGUF via llama.cpp in omp";
  };

  config = {
    assertions = [
      {
        assertion = enabled == [ ] || omp.enable;
        message = "Local model integrations require my.ai.omp.enable.";
      }
      {
        assertion = !cfg.glimmer.enable || supportsGlimmer;
        message = "Glimmer GGUF requires an x86_64 NVIDIA Linux workstation.";
      }
    ];

    # Keep status and explicit removal available after disabling a model.
    hm.home.packages = lib.mkIf omp.enable ([ models ] ++ lib.optional cfg.glimmer.enable llama);
  };
}
