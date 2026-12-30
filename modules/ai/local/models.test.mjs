import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import test from "node:test";

function fixture(t) {
  const home = mkdtempSync(join(tmpdir(), "models-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const cache = join(home, ".omp/agent/cache");
  const repo = join(cache, "tiny-models/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8");
  const detector = join(cache, "tiny-models/istupakov/silero-vad-onnx/silero_vad.onnx");
  mkdirSync(repo, { recursive: true });
  mkdirSync(dirname(detector), { recursive: true });
  writeFileSync(detector, "vad");
  for (const name of ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"]) {
    writeFileSync(join(repo, name), "model");
  }
  const run = (args, input, enabled = "") => spawnSync(process.execPath, [join(import.meta.dirname, "models.mjs"), ...args], {
    input, encoding: "utf8", env: { HOME: home, PATH: home, NIX_CONFIG_MODELS: enabled },
  });
  return { repo, detector, run };
}

test("disabled hosts reject pulls but allow confirmed, model-scoped removal", t => {
  const { repo, detector, run } = fixture(t);
  for (const model of ["parakeet", "glimmer"]) {
    assert.match(run(["pull", model]).stderr, /disabled/);
  }
  const tokens = join(repo, "tokens.txt");
  const partial = join(repo, "encoder.int8.onnx.part");
  writeFileSync(partial, "partial");
  assert.equal(run(["remove", "parakeet"], "\n").status, 0);
  assert.ok(existsSync(tokens));
  assert.equal(run(["remove", "parakeet"], "yes\n").status, 0);
  assert.ok(!existsSync(tokens) && !existsSync(partial));
  assert.ok(existsSync(detector));
});

test("status and removal explain a host without llama.cpp", t => {
  const { run } = fixture(t);
  const status = run(["status"], undefined, "parakeet");
  assert.equal(status.status, 0);
  assert.match(status.stdout, /^parakeet: enabled/m);
  assert.match(status.stdout, /^glimmer: disabled, not supported on this host$/m);
  const removal = run(["remove", "glimmer"], "yes\n");
  assert.equal(removal.status, 1);
  assert.match(removal.stderr, /glimmer is not supported on this host/);
});

test("a failed repair of an evicted runtime keeps cached weights", t => {
  const { run, repo } = fixture(t);
  const result = run(["pull"], undefined, "parakeet");
  assert.match(result.stderr, /spawn omp ENOENT/);
  assert.ok(existsSync(join(repo, "tokens.txt")));
  assert.ok(existsSync(join(repo, "encoder.int8.onnx")));
});
