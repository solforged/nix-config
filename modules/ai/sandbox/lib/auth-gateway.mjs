// On-demand supervisor for the host `omp auth-broker` and `omp auth-gateway`
// processes that temenos-daemon bridges into sandboxes. Starts both on first
// use and stops them after an idle spell once all sessions have detached.

import { spawn } from "node:child_process";
import { closeSync, existsSync, mkdirSync, openSync, readFileSync } from "node:fs";
import net from "node:net";
import { join } from "node:path";

function isPortOpen(port) {
  return new Promise((resolve) => {
    const conn = net.connect({ host: "127.0.0.1", port });
    conn.once("connect", () => {
      conn.destroy();
      resolve(true);
    });
    conn.once("error", () => resolve(false));
  });
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function childAlive(child) {
  return Boolean(child?.pid && child.exitCode === null && child.signalCode === null);
}

function signalProcessGroup(child, signal) {
  if (!childAlive(child)) return;
  try {
    process.kill(-child.pid, signal);
  } catch (err) {
    if (err.code !== "ESRCH") {
      try {
        child.kill(signal);
      } catch {
        // Ignore already-exited child.
      }
    }
  }
}

async function stopChild(child, timeoutMs = 3000) {
  if (!childAlive(child)) return;
  await new Promise((resolve) => {
    const done = () => {
      clearTimeout(killTimer);
      clearTimeout(giveUpTimer);
      child.off("exit", done);
      resolve();
    };
    const killTimer = setTimeout(() => signalProcessGroup(child, "SIGKILL"), timeoutMs);
    const giveUpTimer = setTimeout(done, timeoutMs + 250);
    killTimer.unref?.();
    giveUpTimer.unref?.();
    child.once("exit", done);
    signalProcessGroup(child, "SIGTERM");
  });
}

function spawnLogged(bin, args, { env, logPath }) {
  let logFd = null;
  let stdio = "ignore";
  if (logPath) {
    mkdirSync(join(logPath, ".."), { recursive: true });
    logFd = openSync(logPath, "w");
    stdio = ["ignore", logFd, logFd];
  }
  const child = spawn(bin, args, { detached: true, stdio, env });
  child.unref();
  if (logFd !== null) closeSync(logFd);
  return child;
}

async function waitForReady({ child, name, timeoutMs, check }) {
  const deadline = Date.now() + timeoutMs;
  let exitInfo = null;
  const onExit = (code, signal) => {
    exitInfo = signal ? `signal ${signal}` : `code ${code}`;
  };
  const onError = (err) => {
    exitInfo = err.message;
  };
  child.once("exit", onExit);
  child.once("error", onError);
  try {
    while (Date.now() < deadline) {
      if (exitInfo !== null) {
        throw new Error(`${name} exited during startup (${exitInfo})`);
      }
      if (await check()) return;
      await sleep(100);
    }
    throw new Error(`${name} did not become ready within ${timeoutMs / 1000}s`);
  } finally {
    child.off("exit", onExit);
    child.off("error", onError);
  }
}

export function createAuthGatewayManager({
  ompBin = "",
  brokerPort = 8765,
  gatewayPort = 8766,
  gatewayTokenPath = "",
  logDir = "",
  idleMs = 600_000,
  brokerTimeoutMs = 10_000,
  gatewayTimeoutMs = 15_000,
} = {}) {
  let broker = null;
  let gateway = null;
  let starting = null;
  let idleTimer = null;

  function cancelIdle() {
    if (idleTimer) {
      clearTimeout(idleTimer);
      idleTimer = null;
    }
  }

  function tokenReady() {
    if (!gatewayTokenPath) return true;
    if (!existsSync(gatewayTokenPath)) return false;
    try {
      return readFileSync(gatewayTokenPath, "utf8").trim().length > 0;
    } catch {
      return false;
    }
  }

  async function startLocked() {
    if (!(await isPortOpen(brokerPort))) {
      await stopChild(broker);
      const child = spawnLogged(ompBin, ["auth-broker", "serve", `--bind=127.0.0.1:${brokerPort}`], {
        env: process.env,
        logPath: logDir ? join(logDir, "temenos-broker.log") : "",
      });
      broker = child;
      child.once("exit", () => {
        if (broker === child) broker = null;
      });
      try {
        await waitForReady({
          child,
          name: "omp auth-broker",
          timeoutMs: brokerTimeoutMs,
          check: () => isPortOpen(brokerPort),
        });
      } catch (err) {
        await stopChild(child);
        if (broker === child) broker = null;
        throw err;
      }
    }

    if (!(await isPortOpen(gatewayPort))) {
      await stopChild(gateway);
      const child = spawnLogged(ompBin, ["auth-gateway", "serve", `--bind=127.0.0.1:${gatewayPort}`], {
        env: { ...process.env, OMP_AUTH_BROKER_URL: `http://127.0.0.1:${brokerPort}` },
        logPath: logDir ? join(logDir, "temenos-gateway.log") : "",
      });
      gateway = child;
      child.once("exit", () => {
        if (gateway === child) gateway = null;
      });
      try {
        await waitForReady({
          child,
          name: "omp auth-gateway",
          timeoutMs: gatewayTimeoutMs,
          check: async () => (await isPortOpen(gatewayPort)) && tokenReady(),
        });
      } catch (err) {
        await stopChild(child);
        if (gateway === child) gateway = null;
        throw err;
      }
    }
  }

  async function ensure() {
    cancelIdle();
    if (!ompBin) return;
    if (starting) {
      await starting;
      return;
    }
    starting = startLocked().finally(() => {
      starting = null;
    });
    await starting;
  }

  function scheduleIdle(hasActiveSessions) {
    cancelIdle();
    if (idleMs <= 0 || hasActiveSessions()) return;
    if (!childAlive(broker) && !childAlive(gateway)) return;
    idleTimer = setTimeout(() => {
      idleTimer = null;
      if (!hasActiveSessions()) close().catch(() => {});
    }, idleMs);
    idleTimer.unref?.();
  }

  async function close() {
    cancelIdle();
    const g = gateway;
    const b = broker;
    gateway = null;
    broker = null;
    await Promise.all([stopChild(g), stopChild(b)]);
  }

  function status() {
    return {
      brokerPid: childAlive(broker) ? broker.pid : null,
      gatewayPid: childAlive(gateway) ? gateway.pid : null,
    };
  }

  return { ensure, cancelIdle, scheduleIdle, close, status };
}
