# Preserve /model and preset edits outside the managed local roles. Pruning
# precedes overrides, so only enabled models get their no-fallback policy back.
{ lib, local }:
let
  glimmer = "muse-inference/glimmer_1_5";
  gguf = "llama-glimmer/glimmer_1_5_uncensored";
in
{
  defaultsFiles = [
    ./defaults.yml
    ./presets.yml
  ];
  pruneKeys = [
    # The old seeded preset would shadow the global role.
    "modelPresets.default.modelRoles.dictation"
    "modelRoles.dictation"
    "retry.fallbackChains.dictation"
    "retry.fallbackChains.${glimmer}"
    "retry.fallbackChains.${gguf}"
  ];
  overridesFiles = lib.optional local.parakeet.enable ../local/speech.yml;
  overrides = {
    # Only the session's cache check can turn the microphone on.
    stt.enabled = false;
    retry.fallbackChains =
      lib.optionalAttrs local.glimmer.enable { ${glimmer} = [ ]; }
      // lib.optionalAttrs local.glimmerGguf.enable { ${gguf} = [ ]; };
  };
}
