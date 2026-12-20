import { spawn, spawnSync } from "node:child_process";
import { existsSync, readFileSync, renameSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { createInterface } from "node:readline/promises";
import { parakeetStatus, present, weights } from "./cache.mjs";

const enabled = new Set(process.env.NIX_CONFIG_MODELS?.split(" ").filter(Boolean));
const names = ["parakeet", "glimmer"];

function muse(...args) {
  const result = spawnSync("nix-config-muse", args, { cwd: homedir(), stdio: "inherit" });
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(`Muse ${args[0]} failed`);
}

function glimmerStatus() {
  const data = process.env.XDG_DATA_HOME || join(homedir(), ".local/share");
  const selection = join(data, "muse-inference/default-model");
  if (!existsSync(selection)) return "missing selection";
  const raw = readFileSync(selection, "utf8").trim();
  // Legacy plain-path selections are Glimmer 1.0.
  if (!raw.startsWith("{")) return "not selected";
  let model;
  try {
    model = JSON.parse(raw);
  } catch (error) {
    if (error instanceof SyntaxError) return "invalid selection";
    throw error;
  }
  if (model.model_id !== "glimmer_1_5") return "not selected";
  if (typeof model.path !== "string" || !Array.isArray(model.files)) return "invalid selection";
  if (!present(model.path)) return "missing weights";
  return model.files.every(file => typeof file === "string" && present(join(dirname(model.path), file)))
    ? "cached" : "incomplete";
}

async function pullParakeet() {
  // The setup CLI skips complete *names* even if a file is empty or the
  // shared detector/runtime was evicted. Invalidate only the tiny token file
  // in the latter case, preserving it if the repair fails offline.
  for (const file of weights) {
    if (existsSync(file) && !present(file)) rmSync(file);
  }
  const tokens = weights.at(-1);
  const backup = `${tokens}.setup`;
  if (parakeetStatus() === "missing detector or runtime") renameSync(tokens, backup);
  try {
    // Piped stdout selects noninteractive setup. Ignore project and shell
    // model choices: this pull should always prepare the declared recognizer.
    const child = spawn("omp", ["setup", "speech"], {
      cwd: homedir(),
      env: { ...process.env, PI_CONFIG_FILES: join(import.meta.dirname, "speech.yml") },
      stdio: ["ignore", "pipe", "inherit"],
    });
    child.stdout.pipe(process.stdout, { end: false });
    const code = await new Promise((resolve, reject) => {
      child.once("error", reject);
      child.once("close", resolve);
    });
    if (code !== 0 || parakeetStatus() !== "cached") throw new Error("Parakeet setup incomplete");
    console.log("Run /dictation in an open omp session or start a new session.");
  } finally {
    if (existsSync(backup)) {
      if (present(tokens)) rmSync(backup);
      else renameSync(backup, tokens);
    }
  }
}

async function main([action = "status", name, ...extra]) {
  if (extra.length || (name !== undefined && !names.includes(name))) throw new Error("Expected parakeet or glimmer");
  if (action === "status" && !name) {
    const ready = spawnSync("nix-config-muse", ["ready"], { stdio: "ignore" });
    if (ready.error) throw ready.error;
    const runtime = ready.status === 0 ? "installed" : "missing";
    const speech = parakeetStatus();
    const chat = glimmerStatus();
    console.log(`parakeet: ${enabled.has("parakeet") ? "enabled" : "disabled"}, ${speech}`);
    console.log(`glimmer: ${enabled.has("glimmer") ? "enabled" : "disabled"}, ${chat}, runtime ${runtime}`);
    if (enabled.has("parakeet") && speech !== "cached") console.log("Prepare dictation: models pull parakeet");
    if (enabled.has("glimmer") && (chat !== "cached" || ready.status !== 0)) {
      console.log("Prepare local chat: models pull glimmer");
    }
    return;
  }
  if (action === "pull") {
    if (name && !enabled.has(name)) throw new Error(`${name} is disabled on this host`);
    if (!enabled.size) throw new Error("No local models enabled on this host");
    // Prepare the smaller speech bundle before a multi-GB Glimmer pull.
    for (const model of name ? [name] : names.filter(key => enabled.has(key))) {
      if (model === "parakeet") await pullParakeet();
      else {
        muse("setup");
        muse("pull", "1.5");
      }
    }
    return;
  }
  if (action === "remove" && name) {
    const prompt = createInterface({ input: process.stdin, output: process.stdout });
    try {
      const answer = await prompt.question(`Remove cached ${name} weights? [y/N] `);
      if (!/^y(es)?$/i.test(answer.trim())) return;
    } finally {
      prompt.close();
    }
    if (name === "glimmer") muse("pull", "1.5", "--remove");
    else {
      // Silero, Phonon and the native runtime may be in use by other models.
      for (const path of weights) {
        rmSync(path, { force: true });
        rmSync(`${path}.part`, { force: true });
      }
      console.log("Removed Parakeet weights. Restart open omp sessions before dictating.");
    }
    return;
  }
  throw new Error("Usage: models status | pull [parakeet|glimmer] | remove parakeet|glimmer");
}

main(process.argv.slice(2)).catch(error => {
  console.error(`models: ${error.message}`);
  process.exitCode = 1;
});
