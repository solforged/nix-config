import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import test from "node:test";
import { findDependencyDirs } from "./deps.mjs";

// Names ending in "/" are directories.
function project(t, names) {
  const root = mkdtempSync(join(tmpdir(), "temenos-deps-"));
  t.after(() => rmSync(root, { recursive: true }));
  for (const name of names) {
    mkdirSync(name.endsWith("/") ? join(root, name) : dirname(join(root, name)), { recursive: true });
    if (!name.endsWith("/")) writeFileSync(join(root, name), "");
  }
  return root;
}

test("finds where installs go before anything is installed", (t) => {
  const root = project(t, ["package.json", "pyproject.toml", "web/package.json", "web/bun.lock", "tools/uv.lock"]);
  assert.deepEqual(findDependencyDirs(root), [".venv", "node_modules", "tools/.venv", "web/node_modules"]);
});

test("leaves nested manifests without a lockfile alone", (t) => {
  const root = project(t, ["Cargo.toml", "tests/fixture/package.json", "docs/requirements.txt"]);
  assert.deepEqual(findDependencyDirs(root), []);
});

test("covers installed workspace members but nothing inside dependencies or caches", (t) => {
  const root = project(t, [
    "package.json",
    "node_modules/dep/package-lock.json",
    "node_modules/dep/node_modules/",
    "packages/a/node_modules/",
    ".cache/tool/.venv/",
  ]);
  assert.deepEqual(findDependencyDirs(root), ["node_modules", "packages/a/node_modules"]);
});

test("does not follow or cover symlinks", (t) => {
  const root = project(t, ["package.json", "real/node_modules/"]);
  symlinkSync("real/node_modules", join(root, "node_modules"));
  symlinkSync("real", join(root, "alias"));
  assert.deepEqual(findDependencyDirs(root), ["real/node_modules"]);
});
