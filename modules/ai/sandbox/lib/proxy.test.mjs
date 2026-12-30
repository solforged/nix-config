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

const USAGE = {
  generatedAt: 1,
  reports: [
    {
      provider: "anthropic",
      limits: [
        {
          id: "anthropic:7d",
          label: "Claude 7 Day",
          status: "ok",
          scope: { accountId: "private-account" },
          amount: { unit: "percent", usedFraction: 0.73 },
          window: { id: "7d", resetsAt: 1797948000000 },
        },
        { id: "a", label: "Requests", amount: { unit: "requests", used: 5, limit: 20 } },
        { id: "b", label: "Credits", amount: { unit: "percent", remainingFraction: 0.75 } },
        { id: "c", label: "Unmetered", amount: { unit: "requests" } },
      ],
      metadata: { email: "private@example.com", orgName: "private-org" },
      resetCredits: { credits: [{ id: "private-credit" }] },
    },
  ],
};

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
      res.end(req.url === "/v1/usage" ? JSON.stringify(USAGE) : "upstream ok");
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

test("usage comes without the accounts it belongs to, however the path is written", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "llm-only" });
    const get = (path) => exchange(daemon.paths.gateway, SESSION, `GET ${path} HTTP/1.1\r\nHost: x\r\n\r\n`);

    for (const path of ["/v1/usage", "/v1/usage?provider=x", "/v1/./usage", "/x/../v1/%2e/usage", "http://x/v1/usage"]) {
      const reply = await get(path);
      assert.deepEqual(
        JSON.parse(reply.slice(reply.indexOf("\r\n\r\n"))),
        {
          accounts: [
            {
              provider: "anthropic",
              limits: [
                { label: "Claude 7 Day", status: "ok", usedFraction: 0.73, resetsAt: 1797948000000 },
                { label: "Requests", usedFraction: 0.25 },
                { label: "Credits", usedFraction: 0.25 },
                { label: "Unmetered" },
              ],
            },
          ],
        },
        path,
      );
    }
    for (const path of ["/v1/credentials/check", "/v1/./credentials/check", "http://["]) {
      assert.match(await get(path), /403 Not available/, path);
    }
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

test("the wrapper hears which chat a session has open", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "open" });

    const guest = await openLines(daemon.paths.guestCtrl, SESSION);
    assert.equal((await guest.call({ op: "chat", id: "--net=open" })).ok, false);
    const id = "01a29af8-a549-74ee-968b-c6ec9ca1149a";
    assert.equal((await guest.call({ op: "chat", id })).ok, true);
    assert.deepEqual(await wrapper.next(), { event: "chat", id });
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

const listenOn = (port, host) =>
  new Promise((resolve, reject) => {
    const server = net.createServer((conn) => conn.on("error", () => {}).end("host program"));
    server.on("error", reject);
    server.listen({ port, host }, () => resolve(server));
  });
const refused = (port) =>
  new Promise((resolve) => {
    const conn = net.connect(port, "127.0.0.1");
    conn.on("connect", () => conn.destroy(resolve(false)));
    conn.on("error", () => resolve(true));
  });
const freed = async (port) => {
  for (let i = 0; i < 100; i++) {
    if (await refused(port)) return true;
    await new Promise((r) => setTimeout(r, 20));
  }
  return false;
};

test("a session's web port opens on localhost, and carries a connection both ways", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "open" });
    const guest = await openLines(daemon.paths.guestCtrl, SESSION);
    // 5432, 8085 and 22 are not web ports.
    assert.deepEqual(await guest.call({ op: "ports", ports: [22, 4931, 5432, 8085, "4932"] }), {
      event: "ports",
      ports: { 4931: 4931 },
    });

    // The session finishes sending and hangs up before the browser starts to read.
    for (let size = 0; size <= 1_500_000; size += 100_000) {
      const browser = net.connect(4931, size % 200_000 ? "::1" : "127.0.0.1");
      browser.write("request");
      const { event, port, conn } = await guest.next();
      assert.deepEqual([event, port], ["connect", 4931]);
      const reply = Buffer.alloc(size, "response ");
      const carried = net.createConnection(daemon.paths.guestCtrl);
      carried.write(`${SESSION}${JSON.stringify({ op: "accept", conn })}\nhead `);
      const request = await new Promise((r) => carried.once("data", r));
      assert.equal(request.toString(), "request");
      carried.end(reply);
      await new Promise((r) => setTimeout(r, 30));
      const chunks = [];
      for await (const chunk of browser) chunks.push(chunk);
      assert.equal(Buffer.concat(chunks).length, "head ".length + size);
    }
  }));

test("another session cannot pick up a connection", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "open" });
    await wrapper.call({ ...ATTACH, id: "sess2", token: "tok2", net: "open" });
    const guest = await openLines(daemon.paths.guestCtrl, SESSION);
    await guest.call({ op: "ports", ports: [4931] });
    const other = await openLines(daemon.paths.guestCtrl, "SESSION sess2 tok2\n");
    await other.call({ op: "ports", ports: [4933] });
    const browser = net.connect(4931, "127.0.0.1");
    const { conn } = await guest.next();
    const stolen = await exchange(
      daemon.paths.guestCtrl,
      "SESSION sess2 tok2\n",
      `${JSON.stringify({ op: "accept", conn })}\nforged`,
    );
    assert.equal(stolen, "");
    browser.destroy();
  }));

test("a port in use, on any address or by another session, moves to a free one", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "open" });
    await wrapper.call({ ...ATTACH, id: "sess2", token: "tok2", net: "open" });
    for (const host of ["127.0.0.1", "0.0.0.0", "::1"]) {
      const program = await listenOn(4931, host);
      const guest = await openLines(daemon.paths.guestCtrl, SESSION);
      // 4932 is the session's own, so 4931 cannot move there.
      const { ports } = await guest.call({ op: "ports", ports: [4931, 4932] });
      assert.deepEqual(ports, { 4931: 4933, 4932: 4932 }, host);
      const other = await openLines(daemon.paths.guestCtrl, "SESSION sess2 tok2\n");
      assert.deepEqual((await other.call({ op: "ports", ports: [4932] })).ports, { 4932: 4934 });
      await Promise.all([guest.close(), other.close()]);
      assert.ok((await freed(4932)) && (await freed(4933)) && (await freed(4934)));
      await new Promise((r) => program.close(r));
    }
  }));

test("ports close with the server, the network policy, and the session", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "open" });
    const guest = await openLines(daemon.paths.guestCtrl, SESSION);
    await guest.call({ op: "ports", ports: [4931] });
    assert.deepEqual((await guest.call({ op: "ports", ports: [] })).ports, {});
    assert.ok(await refused(4931));

    await guest.call({ op: "ports", ports: [4931] });
    const open = net.connect(4931, "127.0.0.1");
    open.on("error", () => {});
    await guest.next();
    const host = await openLines(daemon.paths.hostCtl);
    await host.call({ op: "set-net", id: "sess1", net: "llm-only" });
    await new Promise((r) => open.once("close", r));
    assert.deepEqual((await guest.next()).ports, {});
    await host.call({ op: "set-net", id: "sess1", net: "open" });
    assert.deepEqual((await guest.next()).ports, { 4931: 4931 });

    await wrapper.close();
    assert.ok(await freed(4931));
    await guest.close();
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
