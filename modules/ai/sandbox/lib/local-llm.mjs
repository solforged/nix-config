// On-device model servers (local Glimmer) that temenos-daemon starts on demand and
// bridges into sessions under /temenos-local/<provider>/. They stop after an idle spell.

import { spawn } from "node:child_process";
import net from "node:net";
import { homedir, platform } from "node:os";

const LOCAL_LLM_ALLOWED_PATHS = new Set([
  "/v1/models",
  "/v1/chat/completions",
  "/v1/completions",
  "/health",
]);

const LOCAL_LLM_SPECS = {
  "muse-inference": {
    modelId: "glimmer_1_5",
    startupTimeoutMs: 45_000,
    buildArgs: (port) => {
      const args = ["serve", "--host", "127.0.0.1", "--port", String(port), "--context", "500000"];
      if (platform() === "darwin") args.push("--kv-storage", "q4_gs32_zpf16");
      return args;
    },
    waitReady: (child, port, timeoutMs) =>
      new Promise((resolve, reject) => {
        let stderr = "";
        let settled = false;
        const finish = (err) => {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          if (err) reject(err);
          else resolve();
        };
        const timer = setTimeout(
          () => finish(new Error("Muse Inference did not finish loading within 45s")),
          timeoutMs,
        );
        child.once("error", finish);
        child.once("close", () =>
          finish(
            new Error(
              `Muse Inference exited during startup. Check \`models status\` or run \`models pull glimmer\`.\n${stderr.trim()}`,
            ),
          ),
        );
        child.stderr.setEncoding("utf8");
        child.stderr.on("data", (chunk) => {
          stderr = (stderr + chunk).slice(-4096);
          if (stderr.includes("Application startup complete.")) {
            finish(null);
          }
        });
      }).then(async () => {
        const res = await fetch(`http://127.0.0.1:${port}/v1/models`, {
          signal: AbortSignal.timeout(5_000),
        });
        const body = res.ok ? await res.json() : { data: [] };
        if (!Array.isArray(body.data) || !body.data.some((m) => m.id === "glimmer_1_5")) {
          throw new Error("Muse Inference is not serving glimmer_1_5. Run `models pull glimmer`.");
        }
      }),
  },
  "llama-glimmer": {
    modelId: "glimmer_1_5_uncensored",
    startupTimeoutMs: 180_000,
    buildArgs: (port) => [
      "serve",
      "--host",
      "127.0.0.1",
      "--port",
      String(port),
      "--ctx-size",
      "500000",
    ],
    waitReady: (child, port, timeoutMs) =>
      new Promise((resolve, reject) => {
        let stderr = "";
        let settled = false;
        const fail = (err) => {
          if (settled) return;
          settled = true;
          reject(err);
        };
        child.stderr.setEncoding("utf8");
        child.stderr.on("data", (chunk) => {
          stderr = (stderr + chunk).slice(-8192);
        });
        child.once("error", fail);
        child.once("close", (code, sig) =>
          fail(new Error(`llama-server exited during startup (${sig ?? code}).\n${stderr.trim()}`)),
        );
        (async () => {
          const deadline = Date.now() + timeoutMs;
          while (!settled && Date.now() < deadline) {
            try {
              const res = await fetch(`http://127.0.0.1:${port}/health`, {
                signal: AbortSignal.timeout(2_000),
              });
              if (res.ok) break;
            } catch {
              // Model is still loading.
            }
            await new Promise((r) => setTimeout(r, 500));
          }
          if (settled) return;
          if (Date.now() >= deadline) {
            fail(new Error(`llama-server did not finish loading within ${timeoutMs / 1000}s`));
            return;
          }
          try {
            const res = await fetch(`http://127.0.0.1:${port}/v1/models`, {
              signal: AbortSignal.timeout(5_000),
            });
            const body = res.ok ? await res.json() : { data: [] };
            if (!Array.isArray(body.data) || !body.data.some((m) => m.id === "glimmer_1_5_uncensored")) {
              throw new Error("llama-server is not serving glimmer_1_5_uncensored");
            }
            settled = true;
            resolve();
          } catch (err) {
            fail(err);
          }
        })();
      }),
  },
};

export function parseLocalLlmRoute(rawTarget) {
  const prefix = "/temenos-local/";
  if (!rawTarget.startsWith(prefix)) return null;
  const qIdx = rawTarget.indexOf("?");
  const rawPath = qIdx === -1 ? rawTarget : rawTarget.slice(0, qIdx);
  const query = qIdx === -1 ? "" : rawTarget.slice(qIdx);
  if (rawPath.includes("..") || /%2e|%2f|%5c/i.test(rawPath)) {
    return { ok: false, code: 403, reason: "Invalid local LLM path" };
  }
  const rest = rawPath.slice(prefix.length);
  const slash = rest.indexOf("/");
  if (slash <= 0) {
    return { ok: false, code: 403, reason: "Invalid local LLM provider" };
  }
  const provider = rest.slice(0, slash);
  const subpath = rest.slice(slash);
  if (!Object.hasOwn(LOCAL_LLM_SPECS, provider)) {
    return { ok: false, code: 403, reason: `Unknown local LLM provider: ${provider}` };
  }
  if (!LOCAL_LLM_ALLOWED_PATHS.has(subpath)) {
    return { ok: false, code: 403, reason: `Disallowed local LLM endpoint: ${subpath}` };
  }
  return { ok: true, provider, targetPath: `${subpath}${query}` };
}

function allocateLoopbackPort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.unref();
    srv.on("error", reject);
    srv.listen(0, "127.0.0.1", () => {
      const addr = srv.address();
      const port = typeof addr === "object" && addr ? addr.port : 0;
      srv.close((err) => (err ? reject(err) : resolve(port)));
    });
  });
}

export function createLocalLlmManager({ museBin, llamaBin, idleMs = 600_000, staticTargets = {} } = {}) {
  const bins = {
    "muse-inference": museBin || "",
    "llama-glimmer": llamaBin || "",
  };
  /** @type {Map<string, { child: any, port: number, ready: Promise<{ host: string, port: number }>, active: number, idleTimer: any }>} */
  const servers = new Map();

  function stopProvider(provider) {
    const entry = servers.get(provider);
    if (!entry) return;
    servers.delete(provider);
    if (entry.idleTimer) clearTimeout(entry.idleTimer);
    if (entry.child?.pid && entry.child.exitCode === null && entry.child.signalCode === null) {
      try {
        process.kill(-entry.child.pid, "SIGTERM");
      } catch (err) {
        if (err.code !== "ESRCH") {
          try {
            entry.child.kill("SIGTERM");
          } catch {
            // Ignore already-exited child.
          }
        }
      }
    }
  }

  function scheduleIdle(provider, entry) {
    if (entry.idleTimer) clearTimeout(entry.idleTimer);
    if (idleMs <= 0 || entry.active > 0) return;
    entry.idleTimer = setTimeout(() => {
      if (servers.get(provider) === entry && entry.active === 0) {
        stopProvider(provider);
      }
    }, idleMs);
    entry.idleTimer.unref?.();
  }

  async function acquire(provider) {
    if (staticTargets[provider]) {
      return { target: staticTargets[provider], release: () => {} };
    }
    const bin = bins[provider];
    if (!bin) {
      throw Object.assign(new Error(`Local LLM provider '${provider}' is not enabled on this host`), {
        httpCode: 404,
      });
    }
    const spec = LOCAL_LLM_SPECS[provider];
    let entry = servers.get(provider);
    if (!entry || entry.child.exitCode !== null || entry.child.signalCode !== null) {
      stopProvider(provider);
      const port = await allocateLoopbackPort();
      const child = spawn(bin, spec.buildArgs(port), {
        cwd: homedir(),
        detached: true,
        stdio: ["ignore", "ignore", "pipe"],
      });
      child.unref();
      entry = {
        child,
        port,
        active: 0,
        idleTimer: null,
        ready: spec
          .waitReady(child, port, spec.startupTimeoutMs)
          .then(() => ({ host: "127.0.0.1", port }))
          .catch((err) => {
            if (servers.get(provider) === entry) stopProvider(provider);
            throw err;
          }),
      };
      servers.set(provider, entry);
    }

    if (entry.idleTimer) {
      clearTimeout(entry.idleTimer);
      entry.idleTimer = null;
    }
    entry.active += 1;
    let released = false;
    const release = () => {
      if (released) return;
      released = true;
      entry.active = Math.max(0, entry.active - 1);
      scheduleIdle(provider, entry);
    };

    try {
      const target = await entry.ready;
      return { target, release };
    } catch (err) {
      release();
      throw err;
    }
  }

  function closeAll() {
    for (const provider of [...servers.keys()]) stopProvider(provider);
  }

  return { acquire, closeAll };
}
