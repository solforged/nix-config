// Finds where a project keeps installed dependencies. Those hold programs built for one
// operating system, so a session gets its own copies mounted in the same places.

import { readdirSync } from "node:fs";
import { join } from "node:path";

const MAX_DEPTH = 4;
const JS_LOCKFILES = ["bun.lock", "bun.lockb", "package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "yarn.lock"];
const PYTHON_LOCKFILES = ["uv.lock", "poetry.lock", "pdm.lock"];
const PYTHON_MANIFESTS = ["pyproject.toml", "requirements.txt"];
const SKIPPED = ["node_modules", "target", "vendor"];

// Paths relative to `root`. Mounting creates a missing directory in the project itself, so
// one is only asked for where an install would create it: at the root, or by a lockfile.
export function findDependencyDirs(root) {
  const found = [];
  const visit = (dir, depth) => {
    const entries = new Map(readdirSync(join(root, dir), { withFileTypes: true }).map((e) => [e.name, e]));
    const hasAny = (names) => names.some((name) => entries.has(name));
    const isRoot = depth === 0;
    const expected = {
      node_modules: entries.has("package.json") && (isRoot || hasAny(JS_LOCKFILES)),
      ".venv": hasAny(PYTHON_LOCKFILES) || (isRoot && hasAny(PYTHON_MANIFESTS)),
    };
    for (const [name, isExpected] of Object.entries(expected)) {
      const entry = entries.get(name);
      if (entry ? entry.isDirectory() : isExpected) found.push(join(dir, name));
    }
    if (depth === MAX_DEPTH) return;
    for (const entry of entries.values()) {
      if (!entry.isDirectory() || entry.name.startsWith(".") || SKIPPED.includes(entry.name)) continue;
      visit(join(dir, entry.name), depth + 1);
    }
  };
  visit("", 0);
  return found.sort();
}
