import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

MERGER = Path(__file__).resolve().with_name("mkMutableConfig.py")
PAST_NS = 1_000_000_000 * 10**9


def age(path):
    """Backdate `path` so that any later write is visible in its mtime."""
    os.utime(path, ns=(PAST_NS, PAST_NS))


class MergerTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.target = self.root / "out" / "config.json"
        self.target.parent.mkdir()

    def assert_untouched(self, path, content):
        self.assertEqual(path.read_bytes(), content)
        self.assertEqual(path.stat().st_mtime_ns, PAST_NS)
        self.assertEqual(os.listdir(path.parent), [path.name])

    def apply(self, fmt="json", **layers):
        spec = {
            "defaults": {},
            "overrides": {},
            "pruneKeys": [],
            "seedOnly": False,
            "defaultsFiles": [],
            "overridesFiles": [],
            **layers,
        }
        spec_path = self.root / "spec.json"
        spec_path.write_text(json.dumps(spec))
        return subprocess.run(
            [sys.executable, MERGER, fmt, self.target, "600", spec_path],
            capture_output=True,
            text=True,
        )

    def switch(self, **layers):
        result = self.apply(**layers)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(self.target.read_text())

    def test_repeated_switch_does_not_rewrite(self):
        layers = {"defaults": {"a": 1}, "overrides": {"b": {"c": True}}}
        self.switch(**layers)
        age(self.target)
        content = self.target.read_bytes()

        self.switch(**layers)

        self.assert_untouched(self.target, content)

    def test_user_edits_survive_defaults_but_not_overrides(self):
        layers = {
            "defaults": {"ui": {"theme": "dark", "font": 12}},
            "overrides": {"ui": {"telemetry": False}},
        }
        doc = self.switch(**layers)
        doc["ui"].update(theme="light", telemetry=True, user="kept")
        del doc["ui"]["font"]
        self.target.write_text(json.dumps(doc))

        self.assertEqual(
            self.switch(**layers),
            {"ui": {"theme": "light", "font": 12, "telemetry": False, "user": "kept"}},
        )

    def test_prune_removes_only_the_nested_key(self):
        self.target.write_text(
            json.dumps({"a": {"b": {"stale": 1, "user": 2}}, "stale": 3})
        )

        doc = self.switch(pruneKeys=["a.b.stale", "absent.path"])

        self.assertEqual(doc, {"a": {"b": {"user": 2}}, "stale": 3})

    def test_invalid_input_is_preserved(self):
        for content in (b'{"user": ', b'["not", "a", "mapping"]\n'):
            with self.subTest(content=content):
                self.target.write_bytes(content)
                age(self.target)

                result = self.apply(overrides={"managed": True})

                self.assertNotEqual(result.returncode, 0)
                self.assert_untouched(self.target, content)

    def test_disable_gguf_drops_the_managed_chain_and_keeps_user_edits(self):
        def activate(state):
            settings = json.loads(os.environ[f"OMP_GGUF_{state}"])
            result = self.apply("yaml", **settings)
            self.assertEqual(result.returncode, 0, result.stderr)
            return yaml.safe_load(self.target.read_text())

        chain = "llama-glimmer/glimmer_1_5_uncensored"
        doc = activate("ON")
        self.assertEqual(doc["retry"]["fallbackChains"][chain], [])

        doc["retry"]["fallbackChains"]["user/model"] = ["user/fallback"]
        doc["modelRoles"]["default"] = "user/model"
        self.target.write_text(yaml.safe_dump(doc))
        del doc["retry"]["fallbackChains"][chain]

        self.assertEqual(activate("OFF"), doc)
        age(self.target)
        content = self.target.read_bytes()
        activate("OFF")
        self.assert_untouched(self.target, content)


if __name__ == "__main__":
    unittest.main()
