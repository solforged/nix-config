import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import http from "node:http";
import net from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { createTemenosDaemon } from "./proxy.mjs";

// Connects, writes each chunk (with a pause between them), and resolves on close.
function exchange(sockPath, ...chunks) {
  return new Promise((resolve, reject) => {
    const conn = net.createConnection(sockPath);
    let data = "";
    conn.setEncoding("utf8");
    conn.on("error", reject);
    conn.on("data", (chunk) => {
      data += chunk;
    });
    conn.on("close", () => resolve(data));
    conn.on("connect", async () => {
      for (const chunk of chunks) {
        conn.write(chunk);
        await new Promise((r) => setTimeout(r, 20));
      }
    });
  });
}

// A line-oriented JSON connection, as the `temenos` wrapper holds to ctl.sock.
async function openLines(sockPath, preamble = "") {
  const conn = net.createConnection(sockPath);
  const queue = [];
  const waiting = [];
  let buf = "";
  conn.setEncoding("utf8");
  conn.on("data", (chunk) => {
    buf += chunk;
    for (let i = buf.indexOf("\n"); i !== -1; i = buf.indexOf("\n")) {
      const msg = JSON.parse(buf.slice(0, i));
      buf = buf.slice(i + 1);
      if (waiting.length > 0) waiting.shift()(msg);
      else queue.push(msg);
    }
  });
  await new Promise((r) => conn.once("connect", r));
  if (preamble) conn.write(preamble);
  const next = () => (queue.length > 0 ? Promise.resolve(queue.shift()) : new Promise((r) => waiting.push(r)));
  return {
    next,
    call(msg) {
      conn.write(`${JSON.stringify(msg)}\n`);
      return next();
    },
    close: () => new Promise((r) => conn.once("close", r).destroy()),
  };
}

async function withDaemon(run) {
  const dir = mkdtempSync(join(tmpdir(), "tmns-"));
  const seen = [];
  const upstream = http.createServer((req, res) => {
    let body = "";
    req.on("data", (c) => {
      body += c;
    });
    req.on("end", () => {
      seen.push({ url: req.url, auth: req.headers.authorization, kv: req.headers.session_id, body });
      res.end("upstream ok");
    });
  });
  await new Promise((r) => upstream.listen(0, "127.0.0.1", r));
  const daemon = await createTemenosDaemon({
    runDir: dir,
    gatewayPort: upstream.address().port,
    gatewayToken: "host-token",
    localLlmTargets: { "muse-inference": { host: "127.0.0.1", port: upstream.address().port } },
    resolveHost: async (host) => [
      { address: host === "tailnet.example" ? "100.64.0.9" : "127.0.0.1", family: 4 },
    ],
  });
  try {
    await run({ daemon, seen });
  } finally {
    await daemon.close();
    upstream.close();
    rmSync(dir, { recursive: true, force: true });
  }
}

const ATTACH = {
  op: "attach",
  id: "sess1",
  token: "tok1",
  nixToken: "nix-secret",
  memory: "rw",
  scope: "src",
};
const SESSION = "SESSION sess1 tok1\n";
const NIX = "SESSION nix-daemon nix-secret\n";
const connectTo = (host) => `CONNECT ${host}:443 HTTP/1.1\r\n\r\n`;

test("llm-only reaches the gateway with the host's token, and nothing else", () =>
  withDaemon(async ({ daemon, seen }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    assert.equal((await wrapper.call({ ...ATTACH, net: "llm-only" })).ok, true);

    assert.match(await exchange(daemon.paths.proxy, SESSION, connectTo("example.com")), /403 Blocked by temenos/);

    const reply = await exchange(
      daemon.paths.gateway,
      SESSION,
      "POST /v1/pi/stream HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer guest\r\nContent-Length: 5\r\n\r\n",
      "hello",
    );
    assert.match(reply, /upstream ok/);
    assert.deepEqual(seen, [
      { url: "/v1/pi/stream", auth: "Bearer host-token", kv: undefined, body: "hello" },
    ]);
  }));

test("net=off closes the gateway too, and the wrapper hears about live changes", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "open" });

    const guest = await openLines(daemon.paths.guestCtrl, SESSION);
    assert.equal((await guest.call({ op: "set-net", net: "off" })).net, "off");
    assert.deepEqual(await wrapper.next(), { event: "net", net: "off" });
    assert.match(await exchange(daemon.paths.gateway, SESSION, "GET / HTTP/1.1\r\n\r\n"), /403 Session is airgapped/);

    const back = await guest.call({ op: "set-net", net: "open" });
    assert.equal(back.requiresHostConfirm, true);
  }));

test("open still refuses private addresses", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "open" });
    assert.match(await exchange(daemon.paths.proxy, SESSION, connectTo("tailnet.example")), /private or tailnet/);
  }));

test("the Nix identity needs this boot's token and never reaches the gateway", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "llm-only" });
    const guessed = "SESSION nix-daemon system-nix-daemon\n";
    assert.match(await exchange(daemon.paths.proxy, guessed, connectTo("cache.nixos.org")), /407/);
    assert.match(await exchange(daemon.paths.gateway, NIX, "GET / HTTP/1.1\r\n\r\n"), /403 Unknown/);
    assert.match(await exchange(daemon.paths.proxy, NIX, connectTo("api.github.com")), /403 Blocked by temenos/);
    // Allowed by policy, then stopped only because this test resolves it to loopback.
    assert.match(await exchange(daemon.paths.proxy, NIX, connectTo("cache.nixos.org")), /private or tailnet/);
  }));

test("a session ends with the wrapper's connection", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "open" });
    assert.equal(daemon.sessions.size, 1);
    await wrapper.close();
    assert.match(await exchange(daemon.paths.proxy, SESSION, connectTo("example.com")), /407/);
    assert.equal(daemon.sessions.size, 0);
  }));

test("net=off still reaches the on-device model, on its own KV session and allowed paths only", () =>
  withDaemon(async ({ daemon, seen }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "off" });
    const ask = (method, path, ...body) =>
      exchange(
        daemon.paths.gateway,
        SESSION,
        `${method} /temenos-local/${path} HTTP/1.1\r\nAuthorization: Bearer guest\r\nsession_id: other\r\nContent-Length: ${body.join("").length}\r\n\r\n`,
        ...body,
      );
    assert.match(await ask("POST", "muse-inference/v1/chat/completions", "hello"), /upstream ok/);
    assert.deepEqual(seen, [
      { url: "/v1/chat/completions", auth: undefined, kv: "temenos-sess1-other", body: "hello" },
    ]);
    assert.match(await ask("GET", "muse-inference/v1/admin"), /^HTTP\/1\.1 403 /);
    assert.match(await ask("GET", "muse-inference/v1/../v1/models"), /^HTTP\/1\.1 403 /);
    assert.match(await ask("GET", "llama-glimmer/v1/models"), /^HTTP\/1\.1 404 /);
  }));
