import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, relative } from "node:path";
import test from "node:test";
import { findNestedGit, includedConfigs, submoduleGitDirs } from "./git-dirs.mjs";

function project(t, { repos = [], files = {} }) {
  const root = mkdtempSync(join(tmpdir(), "temenos-git-"));
  t.after(() => rmSync(root, { recursive: true }));
  for (const dir of repos) {
    for (const name of ["objects", "refs"]) mkdirSync(join(root, dir, name), { recursive: true });
    writeFileSync(join(root, dir, "HEAD"), "ref: refs/heads/main\n");
  }
  for (const [name, text] of Object.entries(files)) {
    mkdirSync(dirname(join(root, name)), { recursive: true });
    writeFileSync(join(root, name), text);
  }
  return root;
}

test("finds repositories at any depth, in hidden folders and inside each other", (t) => {
  const repos = [".git", ".cache/upstream/a/.git", ".cache/upstream/a/deep/er/b/.git"];
  const root = project(t, { repos });
  assert.deepEqual(findNestedGit(root), { dirs: repos.slice(1).map((dir) => join(root, dir)), links: [] });
});

test("tells links to Git data from repositories and from markers", (t) => {
  const root = project(t, {
    files: { "lib/.git": "gitdir: ../.git/modules/lib\n", "cache/.git": "", "half/.git/HEAD": "ref: refs/heads/main\n" },
  });
  assert.deepEqual(findNestedGit(root), { dirs: [], links: [join(root, "lib/.git")] });
});

test("finds submodules whose names contain slashes, one level at a time", (t) => {
  const root = project(t, { repos: [".git", ".git/modules/lib", ".git/modules/lib/modules/inner", ".git/modules/vendor/x"] });
  const found = (dir) => submoduleGitDirs(join(root, dir)).map((path) => relative(root, path));
  assert.deepEqual(found(".git"), [".git/modules/lib", ".git/modules/vendor/x"]);
  assert.deepEqual(found(".git/modules/lib"), [".git/modules/lib/modules/inner"]);
  assert.deepEqual(found(".git/modules/vendor/x"), []);
});

test("finds what a config includes: missing, conditional, and through other files", (t) => {
  const root = project(t, {
    files: {
      ".git/config": '[core]\n\tbare = false\n[include]\n\tpath = remotes\n\tpath = "../shared settings"\n',
      ".git/remotes": '[includeIf "onbranch:no-such-branch"]\n\tpath = sub/later\n[include]\n\tpath = config\n',
      ".git/sub/later": "[include]\n\tpath = /etc/gitconfig-elsewhere\n",
      ".git/plain": "[core]\n\tbare = false\n",
    },
  });
  const expected = ["/etc/gitconfig-elsewhere", join(root, ".git/remotes"), join(root, ".git/sub/later"), join(root, "shared settings")];
  assert.deepEqual(includedConfigs(join(root, ".git/config")), expected.sort());
  assert.deepEqual(includedConfigs(join(root, ".git/plain")), []);
  assert.deepEqual(includedConfigs(join(root, ".git/config.worktree")), []);
});
