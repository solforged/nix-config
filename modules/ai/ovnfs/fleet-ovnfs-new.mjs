#!/usr/bin/env node
// Open an ovnfs checkout, unless the folder would expose a path that the agent
// sandbox hides. The daemon runs outside the sandbox and serves checkouts where
// the sandbox allows reads, so a checkout of `~/.config` would expose
// `~/.config/gh`.
//
// Usage: fleet-ovnfs-new [--name NAME] [--rev REV] [DIR]  (prints the path)
//
// Claude Code runs this outside its sandbox in place of `ovnfs new`. It is a
// command, not a PreToolUse hook, because a hook sees only the shell text and
// would have to expand quotes, variables, and globs to learn the folder.
import { spawnSync } from "node:child_process";
import { readFileSync, realpathSync, statSync } from "node:fs";
import { userInfo } from "node:os";
import { dirname, join, resolve } from "node:path";
import { parseArgs } from "node:util";

// Compare files, not spellings: letter case and /System/Volumes/Data give one
// folder several paths on macOS.
function fileId(path) {
  const { dev, ino } = statSync(path, { bigint: true });
  return `${dev}:${ino}`;
}

function withParents(path) {
  const parent = dirname(path);
  return parent === path ? [path] : [path, ...withParents(parent)];
}

const lineage = (path) => withParents(realpathSync.native(path)).map(fileId);

const exists = (path) => statSync(path, { throwIfNoEntry: false }) !== undefined;

// Returns why `dir` must not be opened, or null.
export function refusal(dir, { home, denyRead }) {
  const source = lineage(dir);
  if (!source.includes(fileId(home))) return "it is outside the home folder";

  for (const entry of denyRead) {
    const path = resolve(home, entry.replace(/^~\//, ""));
    const literal = path.split(/[*?[]/)[0];
    // A pattern such as `~/.ssh/id_*` protects the folder it matches in.
    const hidden = literal === path ? path : dirname(`${literal}*`);
    const existing = withParents(hidden).find(exists);
    const inside = existing === hidden && source.includes(fileId(hidden));
    if (inside || lineage(existing).includes(source[0])) return `the sandbox hides ${entry}`;
  }
  return null;
}

function main() {
  const { values, positionals } = parseArgs({
    options: { name: { type: "string" }, rev: { type: "string" } },
    allowPositionals: true,
  });
  if (positionals.length > 1) throw new Error("expected at most one folder");

  // The account's home, not $HOME, which the caller controls.
  const home = userInfo().homedir;
  const settings = JSON.parse(readFileSync(join(home, ".claude/settings.json"), "utf8"));
  const dir = realpathSync.native(positionals[0] ?? ".");
  const reason = refusal(dir, { home, denyRead: settings.sandbox.filesystem.denyRead });
  if (reason) throw new Error(`refusing to open ${dir}: ${reason}`);

  const flags = Object.entries(values).map(([key, value]) => `--${key}=${value}`);
  const { status, error } = spawnSync("ovnfs", ["new", ...flags, dir], { stdio: "inherit" });
  if (error) throw error;
  process.exitCode = status ?? 1;
}

if (import.meta.main) {
  try {
    main();
  } catch (error) {
    console.error(`fleet-ovnfs-new: ${error.message}`);
    if (error.code === "EPERM") {
      console.error("This ran inside the agent sandbox. Run it as its own shell call, with nothing else in it.");
    }
    process.exitCode = 1;
  }
}
