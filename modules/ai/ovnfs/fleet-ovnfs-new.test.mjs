import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { refusal } from "./fleet-ovnfs-new.mjs";

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), "fleet-ovnfs-new-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const home = join(root, "home");
  for (const dir of [".config/gh/hosts", ".config/nix", ".ssh", "src/app"]) {
    mkdirSync(join(home, dir), { recursive: true });
  }
  const denyRead = ["~/.config/gh", "~/.ssh/id_*"];
  return { root, home, check: (dir) => refusal(join(home, dir), { home, denyRead }) };
}

test("opens projects, including siblings of hidden folders", (t) => {
  const { check } = fixture(t);
  assert.equal(check("src/app"), null);
  assert.equal(check(".config/nix"), null);
});

test("refuses a hidden folder, its contents, and its parents", (t) => {
  const { check } = fixture(t);
  for (const dir of [".config/gh", ".config/gh/hosts", ".config", "."]) {
    assert.match(check(dir), /hides ~\/\.config\/gh/, dir);
  }
});

test("a pattern protects the folder it matches in", (t) => {
  assert.match(fixture(t).check(".ssh"), /hides ~\/\.ssh\/id_\*/);
});

test("a hidden path that does not exist yet protects its parent only", (t) => {
  const { home } = fixture(t);
  const denyRead = ["~/.config/later/token"];
  assert.match(refusal(join(home, ".config"), { home, denyRead }), /later/);
  assert.equal(refusal(join(home, ".config/nix"), { home, denyRead }), null);
});

test("a symlink is judged by its target", (t) => {
  const { home, check } = fixture(t);
  symlinkSync(join(home, ".config/gh"), join(home, "src/link"));
  assert.match(check("src/link"), /hides/);
});

test("refuses folders outside home", (t) => {
  const { root, home } = fixture(t);
  assert.match(refusal(root, { home, denyRead: [] }), /outside/);
});
