---
description: Update the omp model presets and prove omp accepts them
argument-hint: "[preset, model family, or change]"
---

# Bump model presets

Update `modules/ai/omp/presets.yml` as requested below. If no change is
supplied, compare each preset with the newest models available and propose
updates before editing.

1. List valid IDs with `omp models refresh`, then `omp models find <name>`. Use
   the selectors it prints; don't guess an ID or a thinking level. omp lists
   only providers this host can use, so an empty list usually means missing
   credentials, not a wrong ID.

2. Edit the presets. Keep the top-level `modelRoles` consistent with the preset
   named by `modelPreset`, unless they already differ on purpose.

3. Check that every selector and thinking level exists. This prints the invalid
   ones, plus any provider this host can't check:

   ```sh
   omp models --kind all --json >"${TMPDIR:-/tmp}/omp-models.json"
   yq -o=json modules/ai/omp/presets.yml | jq -r --slurpfile m "${TMPDIR:-/tmp}/omp-models.json" '
     ($m[0].models | map({key: .selector, value: (.thinking // [])}) | from_entries) as $ok
     | ($ok | keys | map(split("/")[0]) | unique) as $providers
     | [ [.modelRoles, .modelPresets[].modelRoles] | map(to_entries[]) | .[]
       | (.value | capture("^(?<id>[^:]+)(:(?<level>.+))?$")) as $v
       | ($v.id | split("/")[0]) as $p
       | if ($providers | index($p)) == null then "unchecked provider: \($p)"
         elif ($ok | has($v.id) | not) or ($v.level != null and ($ok[$v.id] | index($v.level)) == null)
         then "invalid \(.key): \(.value)"
         else empty end ] | unique[]'
   ```

   For an unchecked provider, run this on a host that has it, or check local
   models against `modules/ai/local/`. Report any you couldn't confirm.

4. Confirm omp reads the file before any switch, using it as an overlay:
   `omp config get modelPresets --json --config modules/ai/omp/presets.yml`.
   Individual presets aren't setting keys, so `modelPresets.<name>` always
   reports an unknown setting.

5. Start one short session on each changed preset and confirm it answers:
   `omp -p --no-session --config modules/ai/omp/presets.yml --preset <name> "Reply with ok"`.
   A "Default model … is unavailable" warning means omp fell back to another
   model, so that preset isn't confirmed.

6. Run `direnv exec . lint`.

If the request covers Pi as well, update `~/src/pi-mono/roles.json` and run
`scripts/lint` and `scripts/test` there.

These presets are authoritative overrides: the next switch replaces the managed
model roles, presets, default thinking level, and selected preset in
`~/.omp/agent/config.yml` on every host. Report which live values on this host
differ from the managed file before switching. Leave the edits uncommitted
unless I say otherwise.

## Change (if supplied)

$ARGUMENTS
