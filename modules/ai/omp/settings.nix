# Model presets and top-level model roles are authoritative overrides so preset
# bumps reach every host on switch; other settings stay seeds so local /settings
# edits persist. Pruning precedes overrides, so only enabled models get their
# no-fallback policy back.
{ lib, local }:
let
  gguf = "llama-glimmer/glimmer_1_5_uncensored";
in
{
  defaultsFiles = [
    ./defaults.yml
  ];
  pruneKeys = [
    # The old seeded preset would shadow the global role.
    "modelPresets.default.modelRoles.dictation"
    "modelRoles.dictation"
    "retry.fallbackChains.dictation"
    "retry.fallbackChains.${gguf}"
    # Follow omp's steer default instead of the stale explicit aside.
    "steeringTarget"
  ];
  overridesFiles = [ ./presets.yml ] ++ lib.optional local.parakeet.enable ../local/speech.yml;
  overrides = {
    # Only the session's cache check can turn the microphone on.
    stt.enabled = false;
    retry.fallbackChains = lib.optionalAttrs local.glimmer.enable { ${gguf} = [ ]; };
  };
}
