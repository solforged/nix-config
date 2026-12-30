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
import { randomBytes } from "node:crypto";
import dns from "node:dns/promises";
import { chmodSync, closeSync, existsSync, mkdirSync, openSync, readFileSync, rmSync } from "node:fs";
import net from "node:net";
import { homedir, hostname, userInfo } from "node:os";
import { join } from "node:path";
import tls from "node:tls";
import { createAuthGatewayManager } from "./auth-gateway.mjs";
import {
  evaluateGithubAccess,
  githubAuthorization,
  githubRequestScope,
  hostGithubToken,
  isGithub,
} from "./github.mjs";
import {
  parseSshEd25519PublicKey,
  resolveAllowlistedCommand,
  verifyActionAttestation,
} from "./host-action.mjs";
import { createLocalLlmManager, parseLocalLlmRoute } from "./local-llm.mjs";
import { createPortSharer } from "./ports.mjs";
import {
  formatNetPolicy,
  formatServiceSpec,
  guestUsage,
  isAccessEscalation,
  isBlockedIp,
  isHostAllowed,
  isNetEscalation,
  isServiceAllowed,
  isTrustedNixPrivateHost,
  needsRestart,
  nixEgressPolicy,
  parseGithubAccess,
  parseNetPolicy,
  parseServiceSpec,
} from "./policy.mjs";

const REQUEST_LINE = /^([A-Z]+)\s+(\S+)\s+(HTTP\/\d\.\d)$/;
const MAX_CTRL_LINE = 1024 * 1024;
const MAX_GRAPHQL_BODY = 64 * 1024;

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

function splice(
  client,
  target,
  { preface, reply, failure, connect = net.connect, ready = "connect", onFirstUpstream },
) {
  let connected = false;
  let inspected = false;
  const upstream = connect(target);
  upstream.on("error", () => {
    if (connected) client.destroy();
    else writeHttpError(client, 502, failure);
  });
  upstream.on(ready, () => {
    connected = true;
    if (reply) client.write(reply);
    if (preface.length > 0) upstream.write(preface);
    if (onFirstUpstream) {
      upstream.once("data", (chunk) => {
        if (!inspected) {
          inspected = true;
          onFirstUpstream(chunk);
        }
      });
    }
    client.pipe(upstream);
    upstream.pipe(client);
  });
  client.on("close", () => upstream.destroy());
}

// Reads a fixed Content-Length request body for GraphQL scoping without buffering
// large or chunked payloads.
function readExactBody(socket, initialBuf, length, maxBytes) {
  if (!Number.isInteger(length) || length < 0 || length > maxBytes) return Promise.resolve(null);
  if (initialBuf.length >= length) return Promise.resolve(initialBuf.subarray(0, length));
  return new Promise((resolve) => {
    let buf = initialBuf;
    const done = (val) => {
      socket.off("data", onData);
      socket.off("end", onEnd);
      socket.off("error", onEnd);
      socket.pause();
      resolve(val);
    };
    const onData = (chunk) => {
      buf = Buffer.concat([buf, chunk]);
      if (buf.length >= length) done(buf.subarray(0, length));
    };
    const onEnd = () => done(null);
    socket.on("data", onData);
    socket.on("end", onEnd);
    socket.on("error", onEnd);
    socket.resume();
  });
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
  const keepWarm = options.keepWarm ?? process.env.TEMENOS_KEEP_WARM === "true";
  const onGithubBlocked = options.onGithubBlocked ?? null;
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
  const bullaAgentSock = options.bullaAgentSock ?? process.env.TEMENOS_BULLA_AGENT_SOCK ?? "";
  const bullaPubKeyRaw = options.bullaPubKey ?? process.env.TEMENOS_BULLA_PUBKEY ?? "";
  const actionPublicKey = bullaPubKeyRaw ? parseSshEd25519PublicKey(bullaPubKeyRaw) : null;
  const hostName = (options.hostName ?? process.env.TEMENOS_HOST_NAME ?? hostname().split(".")[0]).trim();
  const nhBin = options.nhBin ?? process.env.TEMENOS_NH_BIN ?? "nh";
  const nixBin = options.nixBin ?? process.env.TEMENOS_NIX_BIN ?? "nix";
  const actionPlatform = options.actionPlatform ?? process.platform;
  const hasFlake = options.hasFlake ?? ((dir) => existsSync(join(dir, "flake.nix")));
  const actionChallenges = new Map();
  const actionChildren = new Set();
  const hostEnvPath = () => {
    const user = userInfo().username;
    return [
      "/run/current-system/sw/bin",
      `/etc/profiles/per-user/${user}/bin`,
      "/nix/var/nix/profiles/default/bin",
      "/usr/bin",
      "/bin",
      process.env.PATH || "",
    ]
      .filter(Boolean)
      .join(":");
  };
  const pruneActionChallenges = (nowMs = Date.now()) => {
    for (const [nonce, entry] of actionChallenges) {
      if (entry.expiresAt <= nowMs) actionChallenges.delete(nonce);
    }
  };

  const assertActionEnabled = (session) => {
    if (!actionPublicKey) throw new Error("host actions are not configured (missing Bulla public key)");
    if (session.isolated) throw new Error("host actions are disabled in isolated sessions");
  };

  function issueActionChallenge(session) {
    assertActionEnabled(session);
    const nowMs = Date.now();
    pruneActionChallenges(nowMs);
    let active = 0;
    for (const entry of actionChallenges.values()) {
      if (entry.sessionId === session.id) active++;
    }
    if (active >= 10) throw new Error("too many pending action challenges");
    const nonce = randomBytes(16).toString("base64url");
    actionChallenges.set(nonce, { sessionId: session.id, expiresAt: nowMs + 5 * 60_000 });
    return { ok: true, nonce, host: hostName };
  }

  async function runHostAction(client, session, req) {
    assertActionEnabled(session);
    const att = verifyActionAttestation({
      publicKey: actionPublicKey,
      attestation: req.attestation,
      signature: req.signature,
      expectedHost: hostName,
      expectedCaller: `temenos@${hostName}`,
    });
    pruneActionChallenges(Date.now());
    const challenge = actionChallenges.get(att.nonce);
    if (!challenge || challenge.sessionId !== session.id) {
      throw new Error("unknown, expired, or already-used action challenge nonce");
    }
    actionChallenges.delete(att.nonce);
    const cmd = resolveAllowlistedCommand(att, {
      platform: actionPlatform,
      allowedRoots: session.actionRoots,
      hasFlake,
      nhBin,
      nixBin,
    });

    const env = { ...process.env, PATH: hostEnvPath(), NH_FLAKE: cmd.cwd };
    if (bullaAgentSock && !env.SSH_AUTH_SOCK) env.SSH_AUTH_SOCK = bullaAgentSock;
    if (!String(env.NIX_CONFIG || "").includes("access-tokens")) {
      const roTok = await githubToken("ro").catch(() => "");
      if (roTok) {
        const line = `access-tokens = github.com=${roTok}`;
        env.NIX_CONFIG = env.NIX_CONFIG ? `${env.NIX_CONFIG}\n${line}` : line;
      }
    }
    if (client.destroyed) return;
    const send = (ev) => {
      if (!client.destroyed) client.write(`${JSON.stringify(ev)}\n`);
    };
    send({ ok: true, event: "started", action: att.action, argv: [cmd.bin, ...cmd.argv] });
    const child = spawn(cmd.bin, cmd.argv, { cwd: cmd.cwd, env, stdio: ["ignore", "pipe", "pipe"] });
    actionChildren.add(child);
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (data) => send({ event: "stdout", data }));
    child.stderr.on("data", (data) => send({ event: "stderr", data }));
    const onClientClose = () => {
      if (child.exitCode === null && child.signalCode === null) child.kill("SIGTERM");
    };
    client.once("close", onClientClose);
    const finish = (payload) => {
      actionChildren.delete(child);
      client.off("close", onClientClose);
      send({ event: "exit", ...payload });
      if (!client.destroyed) client.end();
    };
    child.on("error", (err) => finish({ ok: false, code: 127, error: err.message }));
    child.on("close", (code, signal) => finish({ ok: code === 0, code: code ?? 128, signal: signal || undefined }));
  }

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

  function startPrepare({ force = true } = {}) {
    if (!prepareBin) return { ok: false, error: "prepare is not configured" };
    if (!force && prepareChild && prepareChild.exitCode === null && prepareChild.signalCode === null) {
      return { ok: true, started: false, running: true, pid: prepareChild.pid };
    }
    stopPrepare();
    mkdirSync(logDir, { recursive: true });
    const logFd = openSync(join(logDir, "temenos-prepare.log"), "w");
    const child = spawn(prepareBin, prepareArgs, {
      detached: true,
      stdio: ["ignore", logFd, logFd],
      env: { ...process.env, PATH: hostEnvPath() },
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
    return { ok: true, started: true, running: true, pid: child.pid };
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

  function recordGithubAlert(session, detail) {
    if (!session || session.id === "nix-daemon") return;
    const alert = {
      at: new Date().toISOString(),
      target: detail.target,
      host: detail.host,
      path: detail.path,
      status: detail.status ?? 403,
      reason: detail.reason || "outside session GitHub repo scope",
    };
    session.githubAlerts.push(alert);
    if (session.githubAlerts.length > 20) {
      session.githubAlerts.shift();
      session.seenAlerts = Math.max(0, session.seenAlerts - 1);
    }
    session.notify({ event: "github-blocked", ...alert });
    onGithubBlocked?.(session.id, alert);
  }

  async function resolveAndValidateHost(session, host, port) {
    const isNixAttic = session.id === "nix-daemon" && isTrustedNixPrivateHost(host, port);
    const isAllowedService =
      session.id !== "nix-daemon" &&
      session.net.kind !== "off" &&
      isServiceAllowed(session.services, host, port);

    if (!isAllowedService && !isHostAllowed(session.net, host)) {
      return { ok: false, code: 403, reason: "Blocked by temenos net policy" };
    }
    const lookupHost =
      isAllowedService && ["localhost", "host.temenos"].includes(host.trim().toLowerCase().replace(/\.+$/, ""))
        ? "127.0.0.1"
        : host;
    let addrs;
    try {
      addrs = await resolveHost(lookupHost);
    } catch {
      return { ok: false, code: 502, reason: "DNS lookup failed" };
    }
    if (!addrs || addrs.length === 0) {
      return { ok: false, code: 502, reason: "No DNS records" };
    }
    if (!allowPrivateUpstream && !isNixAttic && !isAllowedService) {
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
          const resolved = await resolveAndValidateHost(session, auth.host, auth.port);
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
        const resolved = await resolveAndValidateHost(session, parsedUrl.hostname, port);
        if (!resolved.ok) {
          writeHttpError(client, resolved.code, resolved.reason);
          return;
        }

        const dropped = ["proxy-connection", "proxy-authorization"];
        const added = [];
        let effectiveBody = bodyPrefix;
        let onFirstUpstream;
        if (github) {
          // Whatever the guest sends here is a placeholder.
          dropped.push("authorization");
          let bodyText = "";
          if (
            session.github === "ro" &&
            parsedUrl.hostname.toLowerCase() === "api.github.com" &&
            parsedUrl.pathname === "/graphql"
          ) {
            const clHeader = lines.find((l) => /^content-length\s*:/i.test(l));
            const teHeader = lines.find((l) => /^transfer-encoding\s*:/i.test(l));
            const contentLength = clHeader ? Number(clHeader.split(":")[1].trim()) : NaN;
            if (teHeader || !Number.isInteger(contentLength) || contentLength > MAX_GRAPHQL_BODY) {
              recordGithubAlert(session, {
                target: "uninspected GraphQL request",
                host: parsedUrl.hostname,
                path: parsedUrl.pathname,
                reason: "chunked or oversized GraphQL requires /temenos github ro:all",
              });
              writeHttpError(
                client,
                403,
                "Blocked by temenos",
                "Blocked by temenos: chunked or oversized GraphQL requires /temenos github ro:all",
              );
              return;
            }
            const fullBody = await readExactBody(client, bodyPrefix, contentLength, MAX_GRAPHQL_BODY);
            if (!fullBody) {
              writeHttpError(client, 400, "Incomplete GraphQL request body");
              return;
            }
            effectiveBody = fullBody;
            bodyText = fullBody.toString("utf8");
          }

          const scope = githubRequestScope(parsedUrl.hostname, method, parsedUrl.pathname, bodyText);
          const decision = evaluateGithubAccess(session.github, session.githubRepos, scope);
          if (decision.block) {
            recordGithubAlert(session, {
              target: decision.target,
              host: parsedUrl.hostname,
              path: parsedUrl.pathname,
              reason: decision.reason,
            });
            writeHttpError(
              client,
              403,
              "Blocked by temenos",
              `Blocked by temenos: ${decision.reason} (attempted ${decision.target}); run /temenos github ro:all to allow other repositories`,
            );
            return;
          }
          if (decision.inject) {
            let token;
            try {
              token = await githubToken(decision.tokenAccess);
            } catch (err) {
              writeHttpError(client, 502, "No GitHub token on the host", `No GitHub token on the host: ${err.message}`);
              return;
            }
            if (token) added.push(githubAuthorization(parsedUrl.hostname, token));
          } else if (decision.alertOnUnauthorized) {
            const targetName = decision.alertOnUnauthorized;
            onFirstUpstream = (chunk) => {
              const statusMatch = /^HTTP\/\d\.\d\s+(\d{3})\b/.exec(chunk.subarray(0, 32).toString("latin1"));
              const status = statusMatch ? Number(statusMatch[1]) : 0;
              if (status === 401 || status === 403 || status === 404) {
                recordGithubAlert(session, {
                  target: targetName,
                  host: parsedUrl.hostname,
                  path: parsedUrl.pathname,
                  status,
                  reason: `unauthenticated read failed (HTTP ${status}); token is scoped to this session's repository`,
                });
              }
            };
          }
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
            preface: Buffer.concat([forwarded, effectiveBody]),
            failure: "Upstream connect failed",
            ...(secure && secureUpstream),
            onFirstUpstream,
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
                githubRepos: session.githubRepos,
                services: session.services.map(formatServiceSpec),
                scope: session.scope,
                isolated: session.isolated,
              })}\n`,
            );
            return;
          }
          if (req.op === "drain-alerts") {
            const alerts = session.githubAlerts.slice(session.seenAlerts);
            session.seenAlerts = session.githubAlerts.length;
            client.write(`${JSON.stringify({ ok: true, alerts })}\n`);
            return;
          }
          if (req.op === "action-challenge") {
            client.write(`${JSON.stringify(issueActionChallenge(session))}\n`);
            return;
          }
          if (req.op === "run-action") {
            client.off("data", onData);
            runHostAction(client, session, req).catch((err) => {
              if (!client.destroyed) client.end(`${JSON.stringify({ ok: false, error: err.message })}\n`);
            });
            return;
          }
          if (req.op === "dial-service") {
            const live = lookupSession(frame);
            const targetHost = String(req.host || "");
            const targetPort = Number(req.port);
            if (
              !live ||
              live.net.kind === "off" ||
              !isServiceAllowed(live.services, targetHost, targetPort)
            ) {
              client.end(`${JSON.stringify({ ok: false, error: "service not allowed" })}\n`);
              return;
            }
            client.off("data", onData);
            client.pause();
            const preface = buf;
            buf = Buffer.alloc(0);
            resolveAndValidateHost(live, targetHost, targetPort).then((resolved) => {
              if (!resolved.ok || client.destroyed) {
                if (!client.destroyed) client.end(`${JSON.stringify({ ok: false, error: resolved.reason })}\n`);
                return;
              }
              const upstream = net.connect({ host: resolved.address, port: targetPort, family: resolved.family });
              let connected = false;
              upstream.on("error", () => {
                if (connected) client.destroy();
                else if (!client.destroyed) client.end(`${JSON.stringify({ ok: false, error: "service unreachable" })}\n`);
              });
              upstream.on("connect", () => {
                connected = true;
                client.write(`${JSON.stringify({ ok: true })}\n`);
                if (preface.length > 0) upstream.write(preface);
                client.resume();
                client.pipe(upstream);
                upstream.pipe(client);
              });
              upstream.on("close", () => client.destroy());
              client.on("close", () => upstream.destroy());
            });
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
      return {
        ok: true,
        pid: process.pid,
        sessions: sessions.size,
        prepareRunning: Boolean(prepareChild && prepareChild.exitCode === null && prepareChild.signalCode === null),
      };
    }
    if (req.op === "ensure-gateway") {
      await authGateway.ensure();
      authGateway.scheduleIdle(() => sessions.size > 0);
      return { ok: true, ...authGateway.status() };
    }
    if (req.op === "prepare") {
      return startPrepare({ force: !req.ifIdle });
    }
    if (req.op === "attach") {
      if (!req.id || !req.token) throw new Error("attach needs an id and a token");
      const prev = sessions.get(req.id);
      const services = Array.isArray(req.services) ? req.services.map((s) => parseServiceSpec(String(s))) : [];
      const githubRepos = Array.isArray(req.githubRepos)
        ? [...new Set(req.githubRepos.map((r) => String(r).toLowerCase()).filter(Boolean))]
        : [];
      const actionRoots = Array.isArray(req.actionRoots)
        ? [...new Set(req.actionRoots.map((r) => String(r)).filter(Boolean))]
        : req.cwd
          ? [String(req.cwd)]
          : [];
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
        githubRepos,
        actionRoots,
        githubAlerts: prev?.githubAlerts ?? [],
        seenAlerts: prev?.seenAlerts ?? 0,
        services,
        startedAt: prev?.startedAt || new Date().toISOString(),
        web: prev?.web,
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
          services: s.services.map(formatServiceSpec),
          githubRepos: s.githubRepos,
          githubAlerts: s.githubAlerts,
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
    for (const child of actionChildren) {
      try {
        child.kill("SIGTERM");
      } catch {
        // Ignore already-exited child.
      }
    }
    actionChildren.clear();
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

  if (keepWarm && prepareBin) {
    startPrepare({ force: false });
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
