{
  hmLib,
  lib ? pkgs.lib,
  pkgs,
}:
let
  mergeScript = pkgs.writeText "mutable-config-merge.py" ''
    import json
    import os
    import stat
    import sys
    import tempfile


    def load_doc(fmt, text):
        if not text.strip():
            return {}
        if fmt == "json":
            data = json.loads(text)
        elif fmt == "yaml":
            import yaml

            data = yaml.safe_load(text)
        elif fmt == "toml":
            import tomllib

            data = tomllib.loads(text)
        else:
            raise ValueError(f"unsupported format: {fmt}")

        if data is None:
            return {}
        if not isinstance(data, dict):
            raise ValueError(f"expected mapping root in {fmt} document")
        return data


    def dump_doc(fmt, data):
        if fmt == "json":
            return json.dumps(data, indent=2, sort_keys=True) + "\n"
        if fmt == "yaml":
            import yaml

            return yaml.safe_dump(data, sort_keys=True, allow_unicode=True)
        if fmt == "toml":
            import tomli_w

            return tomli_w.dumps(data)
        raise ValueError(f"unsupported format: {fmt}")


    def deep_merge(base, overlay):
        if isinstance(base, dict) and isinstance(overlay, dict):
            merged = dict(base)
            for key, value in overlay.items():
                merged[key] = (
                    deep_merge(merged[key], value) if key in merged else value
                )
            return merged
        return overlay


    def delete_path(obj, path_spec):
        parts = (
            path_spec.split(".")
            if isinstance(path_spec, str)
            else list(path_spec)
        )
        if not parts:
            return
        cur = obj
        for part in parts[:-1]:
            if not isinstance(cur, dict) or part not in cur:
                return
            cur = cur[part]
        if isinstance(cur, dict):
            cur.pop(parts[-1], None)


    def load_layer(fmt, file_paths, inline):
        merged = {}
        for file_path in file_paths:
            with open(file_path, "r", encoding="utf-8") as fh:
                doc = load_doc(fmt, fh.read())
            merged = deep_merge(merged, doc)
        return deep_merge(merged, inline)


    def main():
        fmt, target_path, mode_str, spec_path = sys.argv[1:5]
        mode = int(mode_str, 8)
        with open(spec_path, "r", encoding="utf-8") as fh:
            spec = json.load(fh)

        defaults = load_layer(fmt, spec["defaultsFiles"], spec["defaults"])
        overrides = load_layer(fmt, spec["overridesFiles"], spec["overrides"])
        prune_keys = spec["pruneKeys"]
        seed_only = spec["seedOnly"]

        is_symlink = os.path.islink(target_path)
        exists = os.path.exists(target_path)

        if seed_only and exists and not is_symlink and os.path.getsize(target_path) > 0:
            return

        existing_text = None
        dynamic = {}
        if exists:
            with open(target_path, "r", encoding="utf-8") as fh:
                existing_text = fh.read()
            dynamic = load_doc(fmt, existing_text)

        if seed_only:
            merged = deep_merge(defaults, overrides)
        else:
            for key_path in prune_keys:
                delete_path(dynamic, key_path)
            merged = deep_merge(deep_merge(defaults, dynamic), overrides)

        rendered = dump_doc(fmt, merged)

        if not is_symlink and exists and existing_text == rendered:
            current_mode = stat.S_IMODE(os.stat(target_path).st_mode)
            if current_mode != mode:
                os.chmod(target_path, mode)
            return

        parent = os.path.dirname(target_path) or "."
        os.makedirs(parent, exist_ok=True)
        fd, tmp_path = tempfile.mkstemp(prefix=".nix-config-merge-", dir=parent)
        try:
            os.fchmod(fd, mode)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(rendered)
            os.replace(tmp_path, target_path)
        except Exception:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
            raise


    if __name__ == "__main__":
        main()
  '';
in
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
  run ${python}/bin/python3 ${mergeScript} \
    ${lib.escapeShellArg format} \
    ${lib.escapeShellArg path} \
    ${lib.escapeShellArg mode} \
    ${specFile}
''
