{
  hmLib,
  lib ? pkgs.lib,
  pkgs,
}:
# Three-layer mutable config merger: defaults * (dynamic - pruneKeys) * overrides.
# Defaults seed missing keys (app/user edits persist); overrides win every switch.
# Removing a key from overrides does not delete it on disk; list it in pruneKeys.
{
  path,
  format ? "json",
  defaults ? { },
  defaultsFiles ? [ ],
  overrides ? { },
  overridesFiles ? [ ],
  pruneKeys ? [ ],
  seedOnly ? false,
  mode ? "600",
}:
assert lib.assertOneOf "format" format [
  "json"
  "yaml"
  "toml"
];
let
  python =
    if format == "json" then
      pkgs.python3
    else if format == "yaml" then
      pkgs.python3.withPackages (ps: [ ps.pyyaml ])
    else
      pkgs.python3.withPackages (ps: [ ps.tomli-w ]);

  specFile = pkgs.writeText "mutable-config-spec.json" (
    builtins.toJSON {
      inherit
        defaults
        overrides
        pruneKeys
        seedOnly
        ;
      defaultsFiles = map (file: "${file}") defaultsFiles;
      overridesFiles = map (file: "${file}") overridesFiles;
    }
  );
in
hmLib.dag.entryAfter [ "linkGeneration" ] ''
  run ${python}/bin/python3 ${./mkMutableConfig.py} \
    ${lib.escapeShellArg format} \
    ${lib.escapeShellArg path} \
    ${lib.escapeShellArg mode} \
    ${specFile}
''
