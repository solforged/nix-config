#!/usr/bin/env node
// Host-side temenos daemon:
//   1. v.sock_3128 : Session-framed HTTP/HTTPS CONNECT egress proxy (live policy,
//                    DNS-rebinding protection, blocks LAN/Tailscale/metadata IPs).
//                    Signs a session's requests to GitHub in, see github.mjs
//   2. v.sock_4000 : omp auth-gateway bridge. The host adds the gateway token, and
//                    the gateway makes the provider call, so no credential enters the VM.
//                    Usage limits come without the accounts they belong to.
//                    /temenos-local/ reaches on-device models instead, even with net=off
//   3. v.sock_4001 : Guest control/status socket (read status + non-escalating net downgrades,
//                    and the session's web servers, see ports.mjs)
//   4. ctl.sock    : Host-only 0600 control socket (attach, live net flips, list)
//
// A session lives exactly as long as the ctl connection its `temenos` wrapper holds.
// The wrapper hears about every live policy change on that connection, and attaches
// again if this daemon restarts, so neither side can act on a stale policy.
//
// An update restarts this daemon while sessions in older VMs go on, so it has to keep
// understanding the guest code of the last few versions.

import { spawn } from "node:child_process";
import dns from "node:dns/promises";
import { chmodSync, closeSync, existsSync, mkdirSync, openSync, readFileSync, rmSync } from "node:fs";
import net from "node:net";
import { homedir } from "node:os";
import { join } from "node:path";
import tls from "node:tls";
import { createAuthGatewayManager } from "./auth-gateway.mjs";
import { githubAuthorization, hostGithubToken, isGithub } from "./github.mjs";
import { createLocalLlmManager, parseLocalLlmRoute } from "./local-llm.mjs";
import { createPortSharer } from "./ports.mjs";
import {
  formatNetPolicy,
  guestUsage,
  isBlockedIp,
  isHostAllowed,
  isAccessEscalation,
  isNetEscalation,
  needsRestart,
  nixEgressPolicy,
  parseGithubAccess,
  parseNetPolicy,
} from "./policy.mjs";

const REQUEST_LINE = /^([A-Z]+)\s+(\S+)\s+(HTTP\/\d\.\d)$/;
const MAX_CTRL_LINE = 1024 * 1024;

function readSessionFrame(socket, onFramed) {
  let buf = Buffer.alloc(0);
  const onData = (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    const nl = buf.indexOf(0x0a);
    if (nl === -1) {
      if (buf.length > 512) {
        socket.destroy();
      }
      return;
    }
    socket.off("data", onData);
    const header = buf.subarray(0, nl).toString("utf8").trim();
    const rest = buf.subarray(nl + 1);
    const parts = header.split(" ");
    if (parts.length < 3 || parts[0] !== "SESSION") {
      socket.destroy();
      return;
    }
    // Tells the guest that the connection made it here; see dialHost in guestd.mjs.
    if (parts[3] === "ack") socket.write("OK\n");
    onFramed({ id: parts[1], token: parts[2] }, rest);
  };
  socket.on("data", onData);
}

function readHttpHeaderBlock(socket, initialBuf, onHead) {
  let buf = initialBuf;
  const check = () => {
    const idx = buf.indexOf("\r\n\r\n");
    if (idx !== -1) {
      socket.off("data", onData);
      // Hold the body until the handler pipes it on; an unread flowing socket drops data.
      socket.pause();
      onHead(buf.subarray(0, idx).toString("latin1"), buf.subarray(idx + 4));
      return true;
    }
    if (buf.length > 32 * 1024) {
      socket.end("HTTP/1.1 431 Request Header Fields Too Large\r\n\r\n");
      return true;
    }
    return false;
  };
  const onData = (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    check();
  };
  if (!check()) {
    socket.on("data", onData);
  }
}

function parseAuthority(authority, defaultPort) {
  if (authority.startsWith("[")) {
    const end = authority.indexOf("]");
    if (end === -1) return null;
    const host = authority.slice(1, end);
    const portStr = authority.slice(end + 1);
    const port = portStr.startsWith(":") ? Number(portStr.slice(1)) : defaultPort;
    if (!Number.isInteger(port) || port < 1 || port > 65535) return null;
    return { host, port };
  }
  const idx = authority.lastIndexOf(":");
  if (idx === -1) return { host: authority, port: defaultPort };
  const host = authority.slice(0, idx);
  const port = Number(authority.slice(idx + 1));
  if (!host || !Number.isInteger(port) || port < 1 || port > 65535) return null;
  return { host, port };
}

function writeHttpError(socket, code, reason, detail = "") {
  const body = `${detail || reason}\n`;
  socket.resume();
  socket.end(
    `HTTP/1.1 ${code} ${reason}\r\n` +
      `Content-Type: text/plain\r\n` +
      `Content-Length: ${Buffer.byteLength(body)}\r\n` +
      `X-Temenos-Reason: ${reason.toLowerCase().replace(/\s+/g, "-")}\r\n` +
      `Connection: close\r\n\r\n${body}`,
  );
}

function writeJson(socket, value) {
  const body = JSON.stringify(value);
  socket.resume();
  socket.end(
    `HTTP/1.1 200 OK\r\n` +
      `Content-Type: application/json\r\n` +
      `Content-Length: ${Buffer.byteLength(body)}\r\n` +
      `Connection: close\r\n\r\n${body}`,
  );
}

// Rebuilds a request head without `dropped` headers. Each proxied connection carries
// one request, except an upgraded one (the gateway's WebSocket tunnel).
function rewriteHead(requestLine, headerLines, dropped, added = []) {
  const upgrade = headerLines.some((l) => /^upgrade\s*:/i.test(l));
  const kept = headerLines.filter((l) => {
    const name = l.slice(0, l.indexOf(":")).trim().toLowerCase();
    return !dropped.includes(name) && (upgrade || name !== "connection");
  });
  const lines = [requestLine, ...kept, ...added];
  if (!upgrade) lines.push("Connection: close");
  return Buffer.from(`${lines.join("\r\n")}\r\n\r\n`, "latin1");
}

function splice(client, target, { preface, reply, failure, connect = net.connect, ready = "connect" }) {
  let connected = false;
  const upstream = connect(target);
  upstream.on("error", () => {
    if (connected) client.destroy();
    else writeHttpError(client, 502, failure);
  });
  upstream.on(ready, () => {
    connected = true;
    if (reply) client.write(reply);
    if (preface.length > 0) upstream.write(preface);
    client.pipe(upstream);
    upstream.pipe(client);
  });
  client.on("close", () => upstream.destroy());
}

// Fails if this process may not open connections, as under an agent's sandbox. One that is
// refused, because the gateway is not up yet, is fine.
function assertMayConnect(port) {
  return new Promise((resolve, reject) => {
    const conn = net.connect({ host: "127.0.0.1", port });
    conn.on("connect", () => {
      conn.destroy();
      resolve();
    });
    conn.on("error", (err) => {
      if (err.code === "EPERM" || err.code === "EACCES") {
        reject(new Error(`temenos-daemon cannot run inside a sandbox that blocks its network (${err.message})`));
      } else resolve();
    });
  });
}

export async function createTemenosDaemon(options = {}) {
  const runDir =
    options.runDir ||
    process.env.TEMENOS_RUN_DIR ||
    join(homedir(), ".local", "state", "temenos", "r");
  const brokerPort = Number(options.brokerPort || process.env.TEMENOS_BROKER_PORT || "8765");
  const gatewayPort = Number(options.gatewayPort || process.env.TEMENOS_GATEWAY_PORT || "8766");
  const gatewayTokenPath =
    options.gatewayTokenPath ||
    process.env.TEMENOS_GATEWAY_TOKEN_PATH ||
    join(homedir(), ".omp", "auth-gateway.token");
  const logDir = options.logDir ?? process.env.TEMENOS_LOG_DIR ?? join(homedir(), ".local", "state");
  const prepareBin = options.prepareBin ?? process.env.TEMENOS_PREPARE_BIN ?? "";
  const prepareArgs = options.prepareArgs ?? ["prepare"];
  const resolveHost =
    options.resolveHost ||
    (async (host) => {
      if (net.isIP(host)) return [{ address: host, family: net.isIP(host) }];
      return dns.lookup(host, { all: true, verbatim: true });
    });
  const allowPrivateUpstream = Boolean(options.allowPrivateUpstream);
  const githubToken = options.githubToken || hostGithubToken;
  const secureUpstream = options.secureUpstream || { connect: tls.connect, ready: "secureConnect" };
  // Sharing one of these while its service is down would hand a session its clients.
  const portSharer = createPortSharer({
    reserved: [gatewayPort, brokerPort],
  });

  const bullaSock = options.bullaSock ?? process.env.TEMENOS_BULLA_SOCK ?? "";

  const authGateway = createAuthGatewayManager({
    ompBin: options.ompBin ?? process.env.TEMENOS_OMP_BIN ?? "",
    brokerPort,
    gatewayPort,
    gatewayTokenPath: options.gatewayToken !== undefined ? "" : gatewayTokenPath,
    logDir,
    idleMs: options.gatewayIdleMs ?? Number(process.env.TEMENOS_GATEWAY_IDLE_MS || "600000"),
    brokerTimeoutMs: options.brokerTimeoutMs,
    gatewayTimeoutMs: options.gatewayTimeoutMs,
  });

  const localLlm = createLocalLlmManager({
    museBin: options.museBin ?? process.env.TEMENOS_MUSE_BIN,
    llamaBin: options.llamaBin ?? process.env.TEMENOS_LLAMA_BIN,
    idleMs: options.localLlmIdleMs ?? Number(process.env.TEMENOS_LOCAL_LLM_IDLE_MS || "600000"),
    staticTargets: options.localLlmTargets,
  });

  let prepareChild = null;
  function stopPrepare() {
    const child = prepareChild;
    prepareChild = null;
    if (!child?.pid || child.exitCode !== null || child.signalCode !== null) return;
    try {
      process.kill(-child.pid, "SIGTERM");
    } catch (err) {
      if (err.code !== "ESRCH") {
        try {
          child.kill("SIGTERM");
        } catch {
          // Ignore already-exited child.
        }
      }
    }
  }

  function startPrepare() {
    if (!prepareBin) return { ok: false, error: "prepare is not configured" };
    stopPrepare();
    mkdirSync(logDir, { recursive: true });
    const logFd = openSync(join(logDir, "temenos-prepare.log"), "w");
    const envPath = [
      "/run/current-system/sw/bin",
      "/nix/var/nix/profiles/default/bin",
      "/usr/bin",
      "/bin",
      process.env.PATH || "",
    ]
      .filter(Boolean)
      .join(":");
    const child = spawn(prepareBin, prepareArgs, {
      detached: true,
      stdio: ["ignore", logFd, logFd],
      env: { ...process.env, PATH: envPath },
    });
    closeSync(logFd);
    prepareChild = child;
    child.on("error", () => {
      if (prepareChild === child) prepareChild = null;
    });
    child.once("exit", () => {
      if (prepareChild === child) prepareChild = null;
    });
    child.unref();
    return { ok: true, started: true, pid: child.pid };
  }

  mkdirSync(runDir, { recursive: true, mode: 0o700 });

  /** @type {Map<string, { id: string, token: string, memory: string, scope: string, isolated: boolean, native: boolean, net: any, github: string, cwd: string, portalDir: string, nixToken: string, startedAt: string, notify: (event: object) => void }>} */
  const sessions = new Map();

  function lookupSession(frame) {
    if (frame.id === "nix-daemon") {
      // Each VM has a Nix daemon and a token of its own, shared by the sessions in it.
      const inVm = [...sessions.values()].filter((s) => s.nixToken && s.nixToken === frame.token);
      if (inVm.length === 0) return null;
      return { id: "nix-daemon", net: nixEgressPolicy(inVm.map((s) => s.net)) };
    }
    const s = sessions.get(frame.id);
    if (!s || s.token !== frame.token) return null;
    return s;
  }

  function setNet(session, next) {
    session.net = next;
    session.notify({ event: "net", net: formatNetPolicy(next) });
    sharePorts(session);
  }

  function setGithub(session, access) {
    session.github = access;
    session.notify({ event: "github", github: access });
  }

  // A page open in the browser has the browser's network, so sharing one would be a way
  // around any policy but "open".
  function sharePorts(session) {
    session.web?.link.set(session.net.kind === "open" ? session.web.ports : []);
  }

  async function resolveAndValidateHost(policy, host) {
    if (!isHostAllowed(policy, host)) {
      return { ok: false, code: 403, reason: "Blocked by temenos net policy" };
    }
    let addrs;
    try {
      addrs = await resolveHost(host);
    } catch {
      return { ok: false, code: 502, reason: "DNS lookup failed" };
    }
    if (!addrs || addrs.length === 0) {
      return { ok: false, code: 502, reason: "No DNS records" };
    }
    if (!allowPrivateUpstream) {
      for (const a of addrs) {
        if (isBlockedIp(a.address)) {
          return { ok: false, code: 403, reason: "Blocked private or tailnet address" };
        }
      }
    }
    return { ok: true, address: addrs[0].address, family: addrs[0].family };
  }

  function handleProxyConnection(client) {
    client.on("error", () => {});
    readSessionFrame(client, (frame, rest) => {
      const session = lookupSession(frame);
      if (!session) {
        writeHttpError(client, 407, "Unknown temenos session");
        return;
      }

      readHttpHeaderBlock(client, rest, async (head, bodyPrefix) => {
        const lines = head.split("\r\n");
        const reqLine = lines[0] || "";
        const m = REQUEST_LINE.exec(reqLine);
        if (!m) {
          writeHttpError(client, 400, "Bad Request");
          return;
        }
        const [, method, target, version] = m;

        if (method === "CONNECT") {
          const auth = parseAuthority(target, 443);
          if (!auth) {
            writeHttpError(client, 400, "Invalid CONNECT authority");
            return;
          }
          const resolved = await resolveAndValidateHost(session.net, auth.host);
          if (!resolved.ok) {
            writeHttpError(client, resolved.code, resolved.reason);
            return;
          }
          splice(
            client,
            { host: resolved.address, port: auth.port, family: resolved.family },
            {
              preface: bodyPrefix,
              reply: `${version} 200 Connection Established\r\n\r\n`,
              failure: "Upstream connect failed",
            },
          );
          return;
        }

        // Plain HTTP proxy request (e.g. GET http://example.com/path HTTP/1.1). One with only
        // a path comes from `gh`, which takes this proxy's socket for the server itself. It
        // asks for encrypted hosts only, some of them not GitHub's own, such as downloads.
        const forServer = target.startsWith("/");
        const hostHeader = lines.find((l) => /^host\s*:/i.test(l))?.replace(/^host\s*:\s*/i, "");
        const parsedUrl = URL.parse(forServer ? `http://${hostHeader}${target}` : target);
        if (!parsedUrl || (forServer && !hostHeader)) {
          writeHttpError(client, 400, "Invalid proxy URL");
          return;
        }
        const github = isGithub(parsedUrl.hostname);
        const secure = forServer || github;
        const port = parsedUrl.port ? Number(parsedUrl.port) : secure ? 443 : 80;
        const resolved = await resolveAndValidateHost(session.net, parsedUrl.hostname);
        if (!resolved.ok) {
          writeHttpError(client, resolved.code, resolved.reason);
          return;
        }

        const dropped = ["proxy-connection", "proxy-authorization"];
        const added = [];
        if (github) {
          // Whatever the guest sends here is a placeholder.
          dropped.push("authorization");
          let token;
          try {
            token = await githubToken(session.github);
          } catch (err) {
            writeHttpError(client, 502, "No GitHub token on the host", `No GitHub token on the host: ${err.message}`);
            return;
          }
          if (token) added.push(githubAuthorization(parsedUrl.hostname, token));
        }
        const forwarded = rewriteHead(
          `${method} ${parsedUrl.pathname}${parsedUrl.search} ${version}`,
          lines.slice(1),
          dropped,
          added,
        );
        splice(
          client,
          { host: resolved.address, port, family: resolved.family, ...(secure && { servername: parsedUrl.hostname }) },
          {
            preface: Buffer.concat([forwarded, bodyPrefix]),
            failure: "Upstream connect failed",
            ...(secure && secureUpstream),
          },
        );
      });
    });
  }

  function readGatewayToken() {
    if (options.gatewayToken !== undefined) return options.gatewayToken;
    return existsSync(gatewayTokenPath) ? readFileSync(gatewayTokenPath, "utf8").trim() : "";
  }

  async function sendUsage(client, token) {
    let accounts;
    try {
      const res = await fetch(`http://127.0.0.1:${gatewayPort}/v1/usage`, {
        headers: { authorization: `Bearer ${token}` },
        signal: AbortSignal.timeout(20_000),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      accounts = guestUsage((await res.json()).reports);
    } catch (err) {
      writeHttpError(client, 502, "Usage unavailable", `Usage unavailable: ${err.message}`);
      return;
    }
    writeJson(client, { accounts });
  }

  async function bridgeLocalLlm(client, session, { method, version, headerLines, bodyPrefix, route }) {
    if (!route.ok) {
      writeHttpError(client, route.code, route.reason);
      return;
    }
    let acquired;
    try {
      acquired = await localLlm.acquire(route.provider);
    } catch (err) {
      writeHttpError(client, err.httpCode || 502, "Local LLM unavailable", err.message);
      return;
    }
    if (client.destroyed) {
      acquired.release();
      return;
    }
    client.on("close", acquired.release);

    // Scope the KV-cache session to this one, so no session can probe another's cache.
    const requested = headerLines.find((l) => /^session_id\s*:/i.test(l)) ?? "";
    const suffix = requested.slice(requested.indexOf(":") + 1).replace(/[^a-zA-Z0-9._-]/g, "").slice(0, 64);
    const { host, port } = acquired.target;
    const forwarded = rewriteHead(
      `${method} ${route.targetPath} ${version}`,
      headerLines,
      ["authorization", "host", "session_id"],
      [`Host: ${host}:${port}`, `session_id: temenos-${session.id}${suffix && `-${suffix}`}`],
    );
    splice(
      client,
      { host, port },
      { preface: Buffer.concat([forwarded, bodyPrefix]), failure: "Local LLM unreachable" },
    );
  }

  function handleGatewayConnection(client) {
    client.on("error", () => {});
    readSessionFrame(client, (frame, rest) => {
      const session = lookupSession(frame);
      if (!session || session.id === "nix-daemon") {
        writeHttpError(client, 403, "Unknown temenos session");
        return;
      }

      readHttpHeaderBlock(client, rest, async (head, bodyPrefix) => {
        const [reqLine, ...headerLines] = head.split("\r\n");
        const m = REQUEST_LINE.exec(reqLine);
        if (!m) {
          writeHttpError(client, 400, "Bad Request");
          return;
        }
        const [, method, path, version] = m;
        // On-device models answer even with net=off: nothing leaves this machine.
        const localRoute = parseLocalLlmRoute(path);
        if (localRoute) {
          await bridgeLocalLlm(client, session, { method, version, headerLines, bodyPrefix, route: localRoute });
          return;
        }
        if (session.net.kind === "off") {
          writeHttpError(client, 403, "Session is airgapped (net=off)");
          return;
        }
        try {
          await authGateway.ensure();
        } catch (err) {
          writeHttpError(client, 502, "Host omp auth-gateway unavailable", err.message);
          return;
        }
        const token = readGatewayToken();
        if (!token) {
          writeHttpError(client, 502, "Host omp auth-gateway has no token yet");
          return;
        }
        // These two describe the user's accounts. The gateway resolves "/v1/./usage" and
        // absolute URLs before it picks a route, so compare what it will see.
        const route = URL.parse(path, "http://gateway")?.pathname;
        if (route === "/v1/usage") {
          await sendUsage(client, token);
          return;
        }
        if (!route || route === "/v1/credentials/check") {
          writeHttpError(client, 403, "Not available in a sandbox");
          return;
        }
        const forwarded = rewriteHead(reqLine, headerLines, ["authorization", "x-api-key", "host"], [
          `Host: 127.0.0.1:${gatewayPort}`,
          `Authorization: Bearer ${token}`,
        ]);
        splice(
          client,
          { host: "127.0.0.1", port: gatewayPort },
          {
            preface: Buffer.concat([forwarded, bodyPrefix]),
            failure: "Host omp auth-gateway unreachable",
          },
        );
      });
    });
  }

  function handleGuestCtrlConnection(client) {
    client.on("error", () => {});
    readSessionFrame(client, (frame, rest) => {
      const session = lookupSession(frame);
      if (!session || session.id === "nix-daemon") {
        client.end(`${JSON.stringify({ ok: false, error: "unauthorized" })}\n`);
        return;
      }
      let buf = rest;
      let web;
      const processLine = (line) => {
        try {
          const req = JSON.parse(line);
          if (req.op === "status") {
            client.write(
              `${JSON.stringify({
                ok: true,
                id: session.id,
                memory: session.memory,
                net: formatNetPolicy(session.net),
                github: session.github,
                scope: session.scope,
                isolated: session.isolated,
              })}\n`,
            );
            return;
          }
          if (req.op === "set-net") {
            const next = parseNetPolicy(String(req.net || ""));
            if (isNetEscalation(session.net, next) || needsRestart(session, next)) {
              client.write(
                `${JSON.stringify({
                  ok: false,
                  requiresHostConfirm: true,
                  error: "this change goes through the host",
                })}\n`,
              );
              return;
            }
            setNet(session, next);
            client.write(
              `${JSON.stringify({ ok: true, net: formatNetPolicy(session.net) })}\n`,
            );
            return;
          }
          if (req.op === "set-github") {
            const next = parseGithubAccess(String(req.github));
            const refused = isAccessEscalation(session.github, next);
            if (!refused) setGithub(session, next);
            client.write(`${JSON.stringify({ ok: !refused, requiresHostConfirm: refused, github: session.github })}\n`);
            return;
          }
          if (req.op === "chat") {
            if (!/^[0-9a-zA-Z][0-9a-zA-Z-]{7,63}$/.test(req.id)) throw new Error("invalid chat id");
            session.notify({ event: "chat", id: req.id });
            client.write(`${JSON.stringify({ ok: true })}\n`);
            return;
          }
          if (req.op === "ports") {
            // This connection can outlast the session, or see it attached again.
            const live = lookupSession(frame);
            if (!live) {
              client.destroy();
              return;
            }
            if (!web) {
              const link = portSharer.open((event) => {
                if (!client.destroyed) client.write(`${JSON.stringify(event)}\n`);
              });
              web = { link, ports: [] };
              live.web?.link.set([]);
              live.web = web;
              client.on("close", () => {
                web.ports = [];
                link.set([]);
              });
            }
            web.ports = Array.isArray(req.ports) ? req.ports : [];
            if (live.web === web) sharePorts(live);
            return;
          }
          if (req.op === "accept") {
            // The rest of this connection belongs to the browser's.
            client.off("data", onData);
            client.pause();
            const live = lookupSession(frame);
            if (live?.web) live.web.link.accept(req.conn, client, buf);
            else client.destroy();
            buf = Buffer.alloc(0);
            return;
          }
          client.write(`${JSON.stringify({ ok: false, error: "unsupported op" })}\n`);
        } catch (err) {
          client.write(`${JSON.stringify({ ok: false, error: err.message })}\n`);
        }
      };

      const drain = () => {
        for (let idx = buf.indexOf(0x0a); idx !== -1; idx = buf.indexOf(0x0a)) {
          const line = buf.subarray(0, idx).toString("utf8").trim();
          buf = buf.subarray(idx + 1);
          if (line) processLine(line);
        }
        if (buf.length > MAX_CTRL_LINE) client.destroy();
      };
      const onData = (chunk) => {
        buf = Buffer.concat([buf, chunk]);
        drain();
      };
      client.on("data", onData);
      drain();
    });
  }

  // `lease` ties sessions to the ctl connection that attached them.
  async function handleHostCtl(req, lease) {
    if (req.op === "ping") {
      return { ok: true, pid: process.pid, sessions: sessions.size };
    }
    if (req.op === "ensure-gateway") {
      await authGateway.ensure();
      authGateway.scheduleIdle(() => sessions.size > 0);
      return { ok: true, ...authGateway.status() };
    }
    if (req.op === "prepare") {
      return startPrepare();
    }
    if (req.op === "attach") {
      if (!req.id || !req.token) throw new Error("attach needs an id and a token");
      const session = {
        id: req.id,
        token: req.token,
        nixToken: req.nixToken || "",
        memory: req.memory,
        scope: req.scope,
        isolated: Boolean(req.isolated),
        // Runs on this machine itself, under nono, instead of in a VM.
        native: Boolean(req.native),
        cwd: req.cwd || "",
        portalDir: req.portalDir || "",
        net: parseNetPolicy(String(req.net)),
        // Sessions from before there was a choice do not send one.
        github: parseGithubAccess(req.github ?? "off"),
        startedAt: sessions.get(req.id)?.startedAt || new Date().toISOString(),
        web: sessions.get(req.id)?.web,
        notify: lease.notify,
      };
      sessions.set(session.id, session);
      lease.sessions.set(session.id, session);
      if (session.net.kind !== "off") authGateway.cancelIdle();
      return { ok: true };
    }
    if (req.op === "set-net") {
      const next = parseNetPolicy(String(req.net || ""));
      if (req.id) {
        const s = sessions.get(req.id);
        if (!s) throw new Error(`session not found: ${req.id}`);
        if (needsRestart(s, next)) throw new Error("a --darwin session changes this itself, with /temenos net");
        setNet(s, next);
        return { ok: true, id: s.id, net: formatNetPolicy(next) };
      }
      // Update all active sessions when no session id is specified.
      const changed = [...sessions.values()].filter((s) => !needsRestart(s, next));
      for (const s of changed) setNet(s, next);
      return {
        ok: true,
        updated: changed.length,
        unchanged: sessions.size - changed.length,
        net: formatNetPolicy(next),
      };
    }
    if (req.op === "set-github") {
      const next = parseGithubAccess(String(req.github));
      const targets = req.id ? [sessions.get(req.id)] : [...sessions.values()];
      if (targets.includes(undefined)) throw new Error(`session not found: ${req.id}`);
      for (const s of targets) setGithub(s, next);
      return { ok: true, updated: targets.length, github: next };
    }
    if (req.op === "list") {
      return {
        ok: true,
        sessions: [...sessions.values()].map((s) => ({
          id: s.id,
          memory: s.memory,
          net: formatNetPolicy(s.net),
          github: s.github,
          scope: s.scope,
          isolated: s.isolated,
          native: s.native,
          cwd: s.cwd,
          portalDir: s.portalDir,
          ports: s.web?.link.list() ?? {},
          startedAt: s.startedAt,
        })),
      };
    }
    throw new Error(`unknown host control op: ${req.op}`);
  }

  function listenUnix(sockPath, mode, handler) {
    rmSync(sockPath, { force: true });
    return new Promise((resolve, reject) => {
      const server = net.createServer(handler);
      server.on("error", reject);
      server.on("connection", (conn) => {
        connections.add(conn);
        conn.on("close", () => connections.delete(conn));
      });
      server.listen(sockPath, () => {
        chmodSync(sockPath, mode);
        resolve(server);
      });
    });
  }

  function handleBullaConnection(client) {
    client.on("error", () => {});
    readSessionFrame(client, (frame, rest) => {
      const session = lookupSession(frame);
      if (!session || !bullaSock) {
        client.destroy();
        return;
      }
      const upstream = net.connect(bullaSock);
      upstream.on("error", () => client.destroy());
      upstream.on("connect", () => {
        if (rest.length > 0) upstream.write(rest);
        client.pipe(upstream);
        upstream.pipe(client);
      });
      client.on("close", () => upstream.destroy());
    });
  }

  const paths = {
    proxy: join(runDir, "v.sock_3128"),
    gateway: join(runDir, "v.sock_4000"),
    guestCtrl: join(runDir, "v.sock_4001"),
    bulla: join(runDir, "v.sock_4002"),
    hostCtl: join(runDir, "ctl.sock"),
  };

  // `temenos` run in such a sandbox cannot reach a running daemon either, so it starts
  // another. That one must not replace the sockets of the daemon that works.
  await assertMayConnect(gatewayPort);

  const connections = new Set();
  const servers = await Promise.all([
    listenUnix(paths.proxy, 0o600, handleProxyConnection),
    listenUnix(paths.gateway, 0o600, handleGatewayConnection),
    listenUnix(paths.guestCtrl, 0o600, handleGuestCtrlConnection),
    listenUnix(paths.bulla, 0o600, handleBullaConnection),
    listenUnix(paths.hostCtl, 0o600, (conn) => {
      let buf = "";
      let chain = Promise.resolve();
      const reply = (message) => {
        if (!conn.destroyed) conn.write(`${JSON.stringify(message)}\n`);
      };
      const lease = { sessions: new Map(), notify: reply };
      conn.setEncoding("utf8");
      conn.on("error", () => {});
      conn.on("close", () => {
        for (const [id, session] of lease.sessions) {
          if (sessions.get(id) !== session) continue;
          sessions.delete(id);
          session.web?.link.set([]);
        }
        authGateway.scheduleIdle(() => sessions.size > 0);
      });
      conn.on("data", (chunk) => {
        buf += chunk;
        let idx;
        while ((idx = buf.indexOf("\n")) !== -1) {
          const line = buf.slice(0, idx).trim();
          buf = buf.slice(idx + 1);
          if (!line) continue;
          chain = chain.then(async () => {
            try {
              reply(await handleHostCtl(JSON.parse(line), lease));
            } catch (err) {
              reply({ ok: false, error: err.message });
            }
          });
        }
      });
    }),
  ]);

  async function close() {
    stopPrepare();
    await authGateway.close();
    localLlm.closeAll();
    for (const conn of connections) conn.destroy();
    await Promise.all([...sessions.values()].map((s) => s.web?.link.set([])));
    await Promise.all(
      servers.map(
        (s) =>
          new Promise((res) => {
            s.close(() => res());
          }),
      ),
    );
    for (const p of Object.values(paths)) rmSync(p, { force: true });
  }

  return { paths, sessions, authGateway, close };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const daemon = await createTemenosDaemon();
  const stop = async () => {
    await daemon.close();
    process.exit(0);
  };
  process.on("SIGTERM", stop);
  process.on("SIGINT", stop);
}
