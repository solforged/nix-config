import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const CLI = fileURLToPath(new URL("cli.mjs", import.meta.url));

// Runs `temenos stop` with one VM on record and a `ps` that does as told. The pid is this
// process, which is alive and not a VM.
function stop(t, ps) {
  const root = mkdtempSync(join(tmpdir(), "temenos-cli-"));
  t.after(() => rmSync(root, { recursive: true }));
  const record = join(root, "vms", "image", "vm.pid");
  mkdirSync(join(root, "vms", "image"), { recursive: true });
  writeFileSync(record, `${process.pid}\n`);
  mkdirSync(join(root, "bin"));
  writeFileSync(join(root, "bin", "ps"), `#!/bin/sh\n${ps}\n`, { mode: 0o755 });
  const { status, stderr } = spawnSync(process.execPath, [CLI, "stop"], {
    encoding: "utf8",
    env: { ...process.env, TEMENOS_STATE_DIR: root, TEMENOS_RUN_DIR: join(root, "r"), PATH: join(root, "bin") },
  });
  return { status, stderr, recorded: existsSync(record) };
}

test("leaves a VM alone when ps cannot say whether it is running", (t) => {
  const { status, stderr, recorded } = stop(t, "echo 'ps: Operation not permitted' >&2; exit 1");
  assert.equal(status, 1);
  assert.match(stderr, /cannot tell whether the microVM is running.*Operation not permitted/);
  assert.ok(recorded);
});

test("clears away a VM whose process is gone", (t) => {
  const { status, recorded } = stop(t, "exit 1");
  assert.equal(status, 0);
  assert.ok(!recorded);
});
