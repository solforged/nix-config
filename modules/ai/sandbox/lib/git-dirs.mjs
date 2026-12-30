// Finds the Git repositories inside a project. Git on the host runs programs that a
// repository's config and hooks name, and `git status` in a project also does so in its
// submodules.

import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

// Package managers leave .git out of what they install.
const SKIPPED = [".git", "node_modules", ".venv"];

function list(dir) {
  try {
    return readdirSync(dir, { withFileTypes: true });
  } catch (err) {
    if (err.code === "ENOENT" || err.code === "EACCES") return [];
    throw err;
  }
}

const isGitDir = (dir) => ["HEAD", "objects", "refs"].every((name) => existsSync(join(dir, name)));

// Some tools leave an empty .git file to stop Git from looking further up.
const isGitLink = (file) => readFileSync(file, "utf8").startsWith("gitdir:");

// Every .git below `root`, but not its own: the directories of whole repositories, and the
// files by which submodules and linked worktrees name theirs.
export function findNestedGit(root) {
  const dirs = [];
  const links = [];
  const visit = (dir) => {
    for (const entry of list(dir)) {
      const path = join(dir, entry.name);
      if (entry.name === ".git" && dir !== root) {
        if (entry.isDirectory() && isGitDir(path)) dirs.push(path);
        if (entry.isFile() && isGitLink(path)) links.push(path);
      }
      if (entry.isDirectory() && !SKIPPED.includes(entry.name)) visit(path);
    }
  };
  visit(root);
  return { dirs: dirs.sort(), links: links.sort() };
}

// Where a repository keeps those of its submodules. Their names can contain slashes.
export function submoduleGitDirs(gitDir) {
  const visit = (dir) =>
    list(dir)
      .filter((entry) => entry.isDirectory())
      .map((entry) => join(dir, entry.name))
      .flatMap((path) => (isGitDir(path) ? [path] : visit(path)));
  return visit(join(gitDir, "modules")).sort();
}
