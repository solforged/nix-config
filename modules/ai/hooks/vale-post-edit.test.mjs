import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { defaultEnv, findConfig, introduced, parseValePath } from "./vale-post-edit.mjs";

const HOOK = join(dirname(fileURLToPath(import.meta.url)), "vale-post-edit.mjs");

test("parseValePath handles explicit path, missing value, and default", () => {
  assert.equal(parseValePath(["--vale", "/nix/store/x/bin/vale"]), "/nix/store/x/bin/vale");
  assert.equal(parseValePath(["--vale"]), "vale");
  assert.equal(parseValePath([]), "vale");
});

test("defaultEnv preserves existing VALE_STYLES_PATH and only injects existing fallback dir", () => {
  const dir = mkdtempSync(join(tmpdir(), "vale-env-"));
  try {
    const existing = { VALE_STYLES_PATH: "/custom/styles" };
    assert.deepEqual(defaultEnv(existing, dir), existing);

    // Missing fallback dir leaves VALE_STYLES_PATH unset for wrapped Nix vale.
    const empty = { XDG_DATA_HOME: join(dir, "xdg") };
    assert.equal(defaultEnv(empty, dir).VALE_STYLES_PATH, undefined);

    const stylesDir = join(dir, "xdg", "vale", "styles");
    mkdirSync(stylesDir, { recursive: true });
    assert.equal(defaultEnv(empty, dir).VALE_STYLES_PATH, stylesDir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("introduced subtracts pre-existing alert counts by check and match", () => {
  const a1 = { Check: "LLMTics.EmDash", Match: "—", Line: 1, Span: [1, 2], Severity: "warning", Message: "m" };
  const a2 = { Check: "LLMTics.EmDash", Match: "—", Line: 4, Span: [5, 6], Severity: "warning", Message: "m" };
  const b1 = { Check: "LLMTics.Vocabulary", Match: "delve", Line: 5, Span: [1, 6], Severity: "warning", Message: "v" };
  assert.deepEqual(introduced([a1], [a1, a2, b1]), [a2, b1]);
  assert.deepEqual(introduced([a1], [a1]), []);
});

test("CLI reports newly introduced prose alerts with exit 2 and ignores non-prose", () => {
  const dir = mkdtempSync(join(tmpdir(), "vale-cli-"));
  try {
    writeFileSync(join(dir, ".vale.ini"), "MinAlertLevel = warning\n");
    const md = join(dir, "doc.md");
    const js = join(dir, "code.js");
    writeFileSync(md, "delve into this\n");
    writeFileSync(js, "const x = 1;\n");

    const stub = join(dir, "fake-vale.sh");
    writeFileSync(
      stub,
      `#!/bin/sh
if printf '%s' "$*" | grep -q -- '--ext='; then
  printf '{}'
else
  printf '{"doc.md":[{"Check":"LLMTics.Vocabulary","Match":"delve","Line":1,"Span":[1,5],"Severity":"warning","Message":"avoid delve"}]}'
fi
`,
    );
    chmodSync(stub, 0o755);

    const nonProse = spawnSync(process.execPath, [HOOK, "--vale", stub], {
      input: JSON.stringify({ tool_input: { file_path: js } }),
      encoding: "utf8",
    });
    assert.equal(nonProse.status, 0);

    const introducedRes = spawnSync(process.execPath, [HOOK, "--vale", stub], {
      input: JSON.stringify({
        tool_input: { file_path: md },
        tool_response: { originalFile: "plain text\n" },
      }),
      encoding: "utf8",
    });
    assert.equal(introducedRes.status, 2);
    assert.match(introducedRes.stderr, /LLMTics\.Vocabulary/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("findConfig falls back to MEMO_VALE_CONFIG for curated wiki pages and skips daily logs", () => {
  const dir = mkdtempSync(join(tmpdir(), "vale-wiki-"));
  try {
    const vault = join(dir, "wiki");
    mkdirSync(join(vault, "daily"), { recursive: true });
    mkdirSync(join(vault, "projects"), { recursive: true });
    const wikiCfg = join(dir, "vale.ini");
    writeFileSync(wikiCfg, "MinAlertLevel = suggestion\n");

    const env = { MEMORY_DIR: vault, MEMO_VALE_CONFIG: wikiCfg };
    assert.deepEqual(findConfig(join(vault, "projects", "foo.md"), env), {
      configPath: wikiCfg,
      cwd: vault,
    });
    assert.equal(findConfig(join(vault, "daily", "2026-12-19.md"), env), null);
    assert.equal(findConfig(join(dir, "outside.md"), env), null);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
