#!/usr/bin/env node
// Guest-side vsock bridge daemon running outside per-session bwrap namespaces.
// Each session gets its own Unix sockets under /run/temenos/s/<id>/socks/;
// guestd injects the unforgeable `SESSION <id> <token> ack\n` preamble before
// splicing traffic over AF_VSOCK to the host temenos-daemon.

import { spawn } from "node:child_process";
import { chmodSync, mkdirSync, readFileSync, rmSync } from "node:fs";
import net from "node:net";
import { join } from "node:path";

const RUN_DIR = process.env.TEMENOS_GUEST_RUN_DIR || "/run/temenos";
const SOCK_PATH = join(RUN_DIR, "guestd.sock");
const SOCAT_BIN = process.env.SOCAT_BIN || "socat";
const ACK = "OK\n";
const ACK_TIMEOUT_MS = 500;
const DIAL_ATTEMPTS = 5;

const PORTS = {
  proxy: 3128,
  gateway: 4000,
  ctrl: 4001,
  bulla: 4002,
};

/** @type {Map<string, { token: string, servers: net.Server[], dir: string }>} */
const sessions = new Map();

// Opens a stream to the host daemon, framed with the session identity outside the sandbox
// boundary. Resolves once the daemon has answered, or null if it did not: vfkit loses the
// odd connection when many open at once, by closing it or by never connecting it.
function dialHost(vsockPort, sessionId, token) {
  return new Promise((resolve) => {
    const child = spawn(SOCAT_BIN, ["STDIO", `VSOCK-CONNECT:2:${vsockPort}`], {
      stdio: ["pipe", "pipe", "ignore"],
    });
    const settle = (result) => {
      clearTimeout(timer);
      child.stdout.off("readable", onReadable);
      if (!result) child.kill("SIGTERM");
      resolve(result);
    };
    const onReadable = () => {
      const ack = child.stdout.read(ACK.length);
      if (ack) settle(ack.toString() === ACK ? child : null);
    };
    const timer = setTimeout(() => settle(null), ACK_TIMEOUT_MS);
    child.on("error", () => settle(null));
    child.on("close", () => settle(null));
    child.stdin.on("error", () => {});
    child.stdout.on("readable", onReadable);
    child.stdin.write(`SESSION ${sessionId} ${token} ack\n`);
  });
}

async function spliceToVsock(clientSocket, vsockPort, sessionId, token) {
  clientSocket.on("error", () => {});
  let child = null;
  for (let attempt = 0; !child && attempt < DIAL_ATTEMPTS; attempt++) {
    if (clientSocket.destroyed) return;
    child = await dialHost(vsockPort, sessionId, token);
  }
  if (!child) {
    clientSocket.destroy();
    return;
  }
  child.stdout.on("error", () => clientSocket.destroy());
  // A client that finished sending may have data still on its way to the host. socat exits
  // by itself soon after the end of its input.
  clientSocket.on("close", () => clientSocket.readableEnded || child.kill("SIGTERM"));
  if (clientSocket.destroyed) child.kill("SIGTERM");
  clientSocket.pipe(child.stdin);
  child.stdout.pipe(clientSocket);
}

function createSessionBridges(id, token) {
  if (!/^[a-zA-Z0-9_-]{1,64}$/.test(id)) {
    throw new Error(`invalid session id: ${id}`);
  }
  if (!/^[a-zA-Z0-9_-]{8,128}$/.test(token)) {
    throw new Error("invalid session token");
  }

  destroySessionBridges(id);

  const dir = join(RUN_DIR, "s", id, "socks");
  mkdirSync(dir, { recursive: true, mode: 0o755 });

  const servers = [];
  for (const [name, port] of Object.entries(PORTS)) {
    const sockFile = join(dir, `${name}.sock`);
    rmSync(sockFile, { force: true });
    const server = net.createServer((client) => {
      spliceToVsock(client, port, id, token);
    });
    server.listen(sockFile, () => {
      try {
        chmodSync(sockFile, 0o666);
      } catch {
        // Ignore chmod errors if socket already removed on fast teardown.
      }
    });
    servers.push(server);
  }

  sessions.set(id, { token, servers, dir });
  return dir;
}

function destroySessionBridges(id) {
  const entry = sessions.get(id);
  if (!entry) return;
  for (const s of entry.servers) {
    try {
      s.close();
    } catch {
      // Ignore close errors during teardown.
    }
  }
  rmSync(entry.dir, { recursive: true, force: true });
  sessions.delete(id);
}

function startNixDaemonProxy() {
  const port = Number(process.env.TEMENOS_NIX_PROXY_PORT || "3129");
  const server = net.createServer((client) => {
    // Written by the host at boot. Sessions cannot see /host/config, so they cannot
    // borrow the Nix daemon's network policy.
    const token = readFileSync("/host/config/nix-token", "utf8").trim();
    spliceToVsock(client, PORTS.proxy, "nix-daemon", token);
  });
  server.listen(port, "127.0.0.1");
}

function handleControlRequest(line) {
  const req = JSON.parse(line);
  if (req.op === "register") {
    const dir = createSessionBridges(req.id, req.token);
    return { ok: true, dir };
  }
  if (req.op === "unregister") {
    destroySessionBridges(req.id);
    return { ok: true };
  }
  if (req.op === "ping") {
    return { ok: true, sessions: sessions.size };
  }
  throw new Error(`unknown op: ${req.op}`);
}

function main() {
  mkdirSync(RUN_DIR, { recursive: true, mode: 0o755 });
  rmSync(SOCK_PATH, { force: true });

  startNixDaemonProxy();

  const control = net.createServer((conn) => {
    let buf = "";
    conn.setEncoding("utf8");
    conn.on("data", (chunk) => {
      buf += chunk;
      let idx;
      while ((idx = buf.indexOf("\n")) !== -1) {
        const line = buf.slice(0, idx).trim();
        buf = buf.slice(idx + 1);
        if (!line) continue;
        try {
          const res = handleControlRequest(line);
          conn.write(`${JSON.stringify(res)}\n`);
        } catch (err) {
          conn.write(`${JSON.stringify({ ok: false, error: err.message })}\n`);
        }
      }
    });
  });

  control.listen(SOCK_PATH, () => {
    chmodSync(SOCK_PATH, 0o660);
  });

  const shutdown = () => {
    for (const id of [...sessions.keys()]) destroySessionBridges(id);
    control.close();
    rmSync(SOCK_PATH, { force: true });
    process.exit(0);
  };
  process.on("SIGTERM", shutdown);
  process.on("SIGINT", shutdown);
}

main();
