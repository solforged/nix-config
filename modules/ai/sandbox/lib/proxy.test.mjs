import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { generateKeyPairSync, sign } from "node:crypto";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import http from "node:http";
import net from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { ACTION_SIG_PREFIX } from "./host-action.mjs";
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

async function withDaemon(run, extraOptions = {}) {
  const dir = mkdtempSync(join(tmpdir(), "tmns-"));
  const seen = [];
  const upstream = http.createServer((req, res) => {
    let body = "";
    req.on("data", (c) => {
      body += c;
    });
    req.on("end", () => {
      seen.push({ url: req.url, auth: req.headers.authorization, kv: req.headers.session_id, body });
      if (req.url.startsWith("/other/private") && !req.headers.authorization) {
        res.writeHead(404);
        res.end("Not Found");
        return;
      }
      res.end(req.url === "/v1/usage" ? JSON.stringify(USAGE) : "upstream ok");
    });
  });
  await new Promise((r) => upstream.listen(0, "127.0.0.1", r));
  const daemon = await createTemenosDaemon({
    runDir: dir,
    gatewayPort: upstream.address().port,
    gatewayToken: "host-token",
    githubToken: async (access) => ({ ro: "read-token", rw: "write-token" })[access] ?? null,
    secureUpstream: { connect: () => net.connect(upstream.address().port, "127.0.0.1"), ready: "connect" },
    localLlmTargets: { "llama-glimmer": { host: "127.0.0.1", port: upstream.address().port } },
    resolveHost: async (host) => {
      const known = {
        "tailnet.example": "100.64.0.9",
        "cache.ostrich-rigel.ts.net": "100.64.0.9",
        "github.com": "192.0.2.1",
        "api.github.com": "192.0.2.1",
        "downloads.example": "192.0.2.1",
      };
      return [{ address: known[host] ?? "127.0.0.1", family: 4 }];
    },
    ...extraOptions,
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

// macOS cannot nest sandboxes, so this is skipped inside a sandboxed build.
const withoutNetwork = (command, env) =>
  spawnSync("/usr/bin/sandbox-exec", ["-p", "(version 1)(allow default)(deny network-outbound)", ...command], {
    encoding: "utf8",
    timeout: 10_000,
    env: { ...process.env, ...env },
  });
const canSandbox = withoutNetwork(["/usr/bin/true"]).status === 0;

test("a daemon started in a sandbox without network leaves the running one its sockets", { skip: !canSandbox }, () =>
  withDaemon(async ({ daemon }) => {
    const { status, stderr } = withoutNetwork(
      [process.execPath, fileURLToPath(new URL("proxy.mjs", import.meta.url))],
      { TEMENOS_RUN_DIR: dirname(daemon.paths.hostCtl) },
    );
    assert.equal(status, 1);
    assert.match(stderr, /cannot run inside a sandbox/);
    const host = await openLines(daemon.paths.hostCtl);
    assert.equal((await host.call({ op: "ping" })).pid, process.pid);
    await host.close();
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
    assert.match(await ask("POST", "llama-glimmer/v1/chat/completions", "hello"), /upstream ok/);
    assert.deepEqual(seen, [
      { url: "/v1/chat/completions", auth: undefined, kv: "temenos-sess1-other", body: "hello" },
    ]);
    assert.match(await ask("GET", "llama-glimmer/v1/admin"), /^HTTP\/1\.1 403 /);
    assert.match(await ask("GET", "llama-glimmer/v1/../v1/models"), /^HTTP\/1\.1 403 /);
  }));

test("GitHub ro is scoped to the session repo, alerts on private cross-repo reads, and unlocks with ro:all/rw", () =>
  withDaemon(async ({ daemon, seen }) => {
    const alerts = [];
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({
      ...ATTACH,
      net: "allow:github.com,api.github.com,downloads.example",
      github: "ro",
      githubRepos: ["me/app"],
    });
    const basic = (token) => `Basic ${Buffer.from(`x-access-token:${token}`).toString("base64")}`;
    const ask = async (request, host, method = "GET", body = "") => {
      seen.length = 0;
      const bodyHeaders = body ? `Content-Length: ${Buffer.byteLength(body)}\r\n` : "";
      const reply = await exchange(
        daemon.paths.proxy,
        `${SESSION}${method} ${request} HTTP/1.1\r\nHost: ${host}\r\nAuthorization: token guest\r\n${bodyHeaders}\r\n${body}`,
      );
      return seen[0] ? { url: seen[0].url, auth: seen[0].auth } : reply;
    };
    const git = (slug = "me/app") => ask(`http://github.com/${slug}.git/info/refs?service=git-upload-pack`, "github.com");

    // Current repo git, REST, safe identity, and scoped GraphQL all get the host read token.
    assert.deepEqual(await git("me/app"), { url: "/me/app.git/info/refs?service=git-upload-pack", auth: basic("read-token") });
    assert.deepEqual(await ask("/user", "api.github.com"), { url: "/user", auth: "Bearer read-token" });
    const scopedGql = JSON.stringify({
      query: "query($o: String!, $r: String!) { repository(owner: $o, name: $r) { pullRequests { nodes { number } } } }",
      variables: { o: "me", r: "app" },
    });
    assert.deepEqual(await ask("/graphql", "api.github.com", "POST", scopedGql), {
      url: "/graphql",
      auth: "Bearer read-token",
    });

    // Public/other repos go unauthenticated (no token leaked) and downloads follow redirects cleanly.
    assert.deepEqual(await git("other/public"), { url: "/other/public.git/info/refs?service=git-upload-pack", auth: undefined });
    assert.deepEqual(await ask("/file", "downloads.example"), { url: "/file", auth: "token guest" });
    assert.match(await ask("/user", "uploads.github.com"), /403 Blocked by temenos/);
    assert.match(await ask("/user", "tailnet.example"), /403 Blocked by temenos/);

    // A private repo outside this session's scope fails unauthenticated (404) and emits an alert.
    assert.deepEqual(await git("other/private"), { url: "/other/private.git/info/refs?service=git-upload-pack", auth: undefined });
    const privAlert = await wrapper.next();
    assert.equal(privAlert.event, "github-blocked");
    assert.equal(privAlert.target, "other/private");
    assert.equal(privAlert.status, 404);

    // Account-wide endpoints and cross-repo GraphQL are blocked and alert both host and session.
    assert.match(await ask("/user/repos", "api.github.com"), /403 Blocked by temenos/);
    alerts.push(await wrapper.next());
    const badGql = JSON.stringify({ query: 'query { repository(owner: "me", name: "secret") { description } }' });
    assert.match(await ask("/graphql", "api.github.com", "POST", badGql), /403 Blocked by temenos/);
    alerts.push(await wrapper.next());
    assert.equal(alerts[0].event, "github-blocked");
    assert.equal(alerts[1].target, "me/secret");

    const guest = await openLines(daemon.paths.guestCtrl, SESSION);
    const drained = await guest.call({ op: "drain-alerts" });
    assert.equal(drained.ok, true);
    assert.equal(drained.alerts.length, 3);

    // ro:all unlocks other repos without write access; rw upgrades to write token; off removes it.
    const host = await openLines(daemon.paths.hostCtl);
    assert.equal((await host.call({ op: "set-github", id: "sess1", github: "ro:all" })).ok, true);
    assert.deepEqual(await wrapper.next(), { event: "github", github: "ro:all" });
    assert.equal((await git("other/private")).auth, basic("read-token"));

    assert.equal((await host.call({ op: "set-github", id: "sess1", github: "rw" })).ok, true);
    assert.deepEqual(await wrapper.next(), { event: "github", github: "rw" });
    assert.equal((await git("me/app")).auth, basic("write-token"));

    await host.call({ op: "set-github", github: "off" });
    assert.equal((await git("me/app")).auth, undefined);
    await Promise.all([guest.close(), host.close(), wrapper.close()]);
  }));

test("nix-daemon can reach the private Attic cache on 443 while sessions stay blocked", async () => {
  const attic = net.createServer((sock) => sock.end("attic-hello"));
  await new Promise((r) => attic.listen(0, "127.0.0.1", r));
  const atticPort = attic.address().port;
  try {
    await withDaemon(
      async ({ daemon }) => {
        const wrapper = await openLines(daemon.paths.hostCtl);
        await wrapper.call({ ...ATTACH, net: "open" });

        // Regular session is still blocked on Tailscale IP even under net=open.
        assert.match(await exchange(daemon.paths.proxy, SESSION, connectTo("cache.ostrich-rigel.ts.net")), /private or tailnet/);

        // nix-daemon cannot bypass private filter on non-443 ports or other Tailscale hosts.
        assert.match(
          await exchange(daemon.paths.proxy, NIX, `CONNECT cache.ostrich-rigel.ts.net:${atticPort} HTTP/1.1\r\n\r\n`),
          /private or tailnet/,
        );
        assert.match(await exchange(daemon.paths.proxy, NIX, connectTo("tailnet.example")), /private or tailnet/);

        // Under llm-only, nix-daemon still passes policy + private-IP check for Attic:443.
        const host = await openLines(daemon.paths.hostCtl);
        await host.call({ op: "set-net", id: "sess1", net: "llm-only" });
        const head = await new Promise((resolve, reject) => {
          const conn = net.createConnection(daemon.paths.proxy);
          let data = "";
          conn.setEncoding("utf8");
          conn.on("error", reject);
          conn.on("connect", () => conn.write(`${NIX}${connectTo("cache.ostrich-rigel.ts.net")}`));
          conn.on("data", (chunk) => {
            data += chunk;
            if (data.includes("\r\n\r\n")) {
              conn.destroy();
              resolve(data);
            }
          });
          conn.on("close", () => resolve(data));
        });
        assert.doesNotMatch(head, /403/);

        // Under net=off, even nix-daemon is blocked.
        await host.call({ op: "set-net", id: "sess1", net: "off" });
        assert.match(await exchange(daemon.paths.proxy, NIX, connectTo("cache.ostrich-rigel.ts.net")), /403 Blocked by temenos/);
        await Promise.all([host.close(), wrapper.close()]);
      },
      {
        resolveHost: async (host) => {
          if (host === "cache.ostrich-rigel.ts.net") return [{ address: "127.0.0.1", family: 4 }];
          return [{ address: "100.64.0.9", family: 4 }];
        },
      },
    );
  } finally {
    attic.close();
  }
});

test("explicit opt-in services allow host loopback TCP and HTTP while keeping other ports blocked", async () => {
  const svc = net.createServer((sock) => {
    sock.once("data", (d) => sock.end(`echo:${d.toString("utf8").trim()}`));
  });
  await new Promise((r) => svc.listen(0, "127.0.0.1", r));
  const svcPort = svc.address().port;
  try {
    await withDaemon(async ({ daemon }) => {
      const wrapper = await openLines(daemon.paths.hostCtl);
      await wrapper.call({
        ...ATTACH,
        net: "llm-only",
        services: [`localhost:${svcPort}`],
      });

      // Raw TCP dial-service works for the declared service and fails for undeclared ports.
      const allowed = await exchange(
        daemon.paths.guestCtrl,
        `${SESSION}${JSON.stringify({ op: "dial-service", host: "127.0.0.1", port: svcPort })}\n`,
        "ping\n",
      );
      assert.match(allowed, /\{"ok":true\}\necho:ping/);

      const denied = await exchange(
        daemon.paths.guestCtrl,
        `${SESSION}${JSON.stringify({ op: "dial-service", host: "127.0.0.1", port: svcPort + 1 })}\n`,
      );
      assert.match(denied, /service not allowed/);

      // CONNECT through proxy also permits host.temenos:<svcPort> while blocking other ports.
      const connectOk = await exchange(
        daemon.paths.proxy,
        SESSION,
        `CONNECT host.temenos:${svcPort} HTTP/1.1\r\n\r\n`,
        "hello\n",
      );
      assert.match(connectOk, /200 Connection Established[\s\S]*echo:hello/);

      // Switching net=off closes service forwarding too.
      const host = await openLines(daemon.paths.hostCtl);
      await host.call({ op: "set-net", id: "sess1", net: "off" });
      const airgapped = await exchange(
        daemon.paths.guestCtrl,
        `${SESSION}${JSON.stringify({ op: "dial-service", host: "127.0.0.1", port: svcPort })}\n`,
      );
      assert.match(airgapped, /service not allowed/);
      await Promise.all([host.close(), wrapper.close()]);
    });
  } finally {
    svc.close();
  }
});

test("a restricted VM leaves the Nix downloads of other VMs alone", () =>
  withDaemon(async ({ daemon }) => {
    const [warm, blind] = await Promise.all([openLines(daemon.paths.hostCtl), openLines(daemon.paths.hostCtl)]);
    await warm.call({ ...ATTACH, net: "open" });
    await blind.call({ ...ATTACH, id: "sess2", token: "tok2", nixToken: "blind-vm", net: "llm-only" });
    const ask = (token) => exchange(daemon.paths.proxy, `SESSION nix-daemon ${token}\n`, connectTo("api.example"));
    assert.match(await ask("blind-vm"), /403 Blocked by temenos/);
    assert.match(await ask("nix-secret"), /403 Blocked private/); // past the policy, to the test's address
    await Promise.all([warm.close(), blind.close()]);
  }));

test("a session on macOS is told to start again rather than that its network closed", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, native: true, net: "open" });
    const guest = await openLines(daemon.paths.guestCtrl, SESSION);
    assert.equal((await guest.call({ op: "set-net", net: "off" })).requiresHostConfirm, true);
    const host = await openLines(daemon.paths.hostCtl);
    assert.equal((await host.call({ op: "set-net", net: "off", id: "sess1" })).ok, false);
    assert.equal((await host.call({ op: "set-net", net: "off" })).unchanged, 1);
    assert.equal((await guest.call({ op: "status" })).net, "open");
    await Promise.all([guest.close(), host.close(), wrapper.close()]);
  }));

test("a session can give up GitHub access but not take more", () =>
  withDaemon(async ({ daemon }) => {
    const wrapper = await openLines(daemon.paths.hostCtl);
    await wrapper.call({ ...ATTACH, net: "open", github: "ro" });
    const guest = await openLines(daemon.paths.guestCtrl, SESSION);
    assert.deepEqual(await guest.call({ op: "set-github", github: "ro:all" }), {
      ok: false,
      requiresHostConfirm: true,
      github: "ro",
    });
    assert.deepEqual(await guest.call({ op: "set-github", github: "rw" }), {
      ok: false,
      requiresHostConfirm: true,
      github: "ro",
    });
    assert.equal((await guest.call({ op: "set-github", github: "off" })).ok, true);
    assert.equal((await guest.call({ op: "set-github", github: "ro" })).ok, false);
    assert.equal((await guest.call({ op: "status" })).github, "off");
    await Promise.all([guest.close(), wrapper.close()]);
  }));

test("the bulla bridge forwards only authenticated sessions to the host sandbox socket", async () => {
  const bullaDir = mkdtempSync(join(tmpdir(), "tmns-bulla-"));
  const bullaSock = join(bullaDir, "temenos.sock");
  const mockBulla = net.createServer((sock) => {
    sock.once("data", (chunk) => {
      sock.end(`bulla-ok:${chunk.toString("utf8").trim()}`);
    });
  });
  await new Promise((r) => mockBulla.listen(bullaSock, r));
  try {
    await withDaemon(
      async ({ daemon }) => {
        const wrapper = await openLines(daemon.paths.hostCtl);
        await wrapper.call({ ...ATTACH, net: "off" });
        const ok = await exchange(daemon.paths.bulla, SESSION, "ping\n");
        assert.equal(ok, "bulla-ok:ping");
        const bad = await exchange(daemon.paths.bulla, "SESSION sess1 wrong\n", "ping\n");
        assert.equal(bad, "");
        await wrapper.close();
      },
      { bullaSock },
    );
  } finally {
    mockBulla.close();
    rmSync(bullaDir, { recursive: true, force: true });
  }
});

async function freePort() {
  const srv = net.createServer();
  await new Promise((resolve, reject) => srv.listen(0, "127.0.0.1", resolve).on("error", reject));
  const { port } = srv.address();
  await new Promise((resolve) => srv.close(resolve));
  return port;
}

test("temenos-daemon starts omp auth-broker and auth-gateway on demand and stops them when idle", async () => {
  const dir = mkdtempSync(join(tmpdir(), "tmns-gw-"));
  const [brokerPort, gatewayPort] = await Promise.all([freePort(), freePort()]);
  const tokenPath = join(dir, "auth-gateway.token");
  const fakeOmp = join(dir, "fake-omp");
  writeFileSync(
    fakeOmp,
    `#!${process.execPath}
const fs = require("node:fs");
const http = require("node:http");
const [sub, , bindFlag] = process.argv.slice(2);
const port = Number(bindFlag.split(":").pop());
const server = http.createServer((req, res) => {
  res.end(sub + ":" + req.headers.authorization);
});
server.listen(port, "127.0.0.1", () => {
  if (sub === "auth-gateway") fs.writeFileSync(${JSON.stringify(tokenPath)}, "managed-token\\n");
});
process.on("SIGTERM", () => server.close(() => process.exit(0)));
`,
  );
  chmodSync(fakeOmp, 0o755);

  const daemon = await createTemenosDaemon({
    runDir: join(dir, "r"),
    logDir: join(dir, "logs"),
    ompBin: fakeOmp,
    brokerPort,
    gatewayPort,
    gatewayTokenPath: tokenPath,
    gatewayIdleMs: 150,
  });
  try {
    assert.deepEqual(daemon.authGateway.status(), { brokerPid: null, gatewayPid: null });

    const wrapper = await openLines(daemon.paths.hostCtl);
    const first = await wrapper.call({ op: "ensure-gateway" });
    assert.equal(first.ok, true);
    assert.ok(first.brokerPid > 0 && first.gatewayPid > 0);

    // Attaching a session cancels idle shutdown and reuses the same children.
    await wrapper.call({ ...ATTACH, net: "llm-only" });
    await new Promise((r) => setTimeout(r, 250));
    assert.deepEqual(daemon.authGateway.status(), {
      brokerPid: first.brokerPid,
      gatewayPid: first.gatewayPid,
    });

    const reply = await exchange(
      daemon.paths.gateway,
      SESSION,
      "GET /v1/models HTTP/1.1\r\nHost: x\r\n\r\n",
    );
    assert.match(reply, /auth-gateway:Bearer managed-token/);

    // Detaching the last session triggers idle shutdown of both managed children.
    await wrapper.close();
    assert.ok(await freed(gatewayPort));
    assert.ok(await freed(brokerPort));
    assert.deepEqual(daemon.authGateway.status(), { brokerPid: null, gatewayPid: null });
  } finally {
    await daemon.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test("keepWarm triggers prepare on startup and ifIdle leaves a running prepare alone", async () => {
  const dir = mkdtempSync(join(tmpdir(), "tmns-warm-"));
  const countFile = join(dir, "count.txt");
  const fakePrepare = join(dir, "fake-temenos");
  writeFileSync(
    fakePrepare,
    `#!/bin/sh
echo x >> ${JSON.stringify(countFile)}
sleep 0.4
`,
  );
  chmodSync(fakePrepare, 0o755);

  await withDaemon(
    async ({ daemon }) => {
      const host = await openLines(daemon.paths.hostCtl);
      // Startup already kicked off prepare; ifIdle must not kill and restart it.
      const res = await host.call({ op: "prepare", ifIdle: true });
      assert.equal(res.ok, true);
      assert.equal(res.started, false);
      assert.equal(res.running, true);
      for (let i = 0; i < 40; i++) {
        try {
          if (readFileSync(countFile, "utf8").trim().length > 0) break;
        } catch {
          // Wait for startup script to write.
        }
        await new Promise((r) => setTimeout(r, 25));
      }
      assert.equal(readFileSync(countFile, "utf8").trim().split("\n").length, 1);
      await host.close();
    },
    { logDir: join(dir, "logs"), prepareBin: fakePrepare, keepWarm: true },
  );
  rmSync(dir, { recursive: true, force: true });
});

test("prepare op runs the configured prepare binary asynchronously and logs output", async () => {
  const dir = mkdtempSync(join(tmpdir(), "tmns-prep-"));
  const marker = join(dir, "prepared.txt");
  const fakePrepare = join(dir, "fake-temenos");
  writeFileSync(
    fakePrepare,
    `#!/bin/sh
printf 'args=%s\\n' "$*"
printf 'done:%s\\n' "$*" > ${JSON.stringify(marker)}
`,
  );
  chmodSync(fakePrepare, 0o755);

  await withDaemon(
    async ({ daemon }) => {
      const host = await openLines(daemon.paths.hostCtl);
      const res = await host.call({ op: "prepare" });
      assert.equal(res.ok, true);
      assert.equal(res.started, true);
      assert.ok(res.pid > 0);
      for (let i = 0; i < 50; i++) {
        try {
          if (readFileSync(marker, "utf8").trim() === "done:prepare") break;
        } catch {
          // Still running.
        }
        await new Promise((r) => setTimeout(r, 40));
      }
      assert.equal(readFileSync(marker, "utf8").trim(), "done:prepare");
      assert.match(readFileSync(join(dir, "logs", "temenos-prepare.log"), "utf8"), /args=prepare/);
      await host.close();
    },
    { logDir: join(dir, "logs"), prepareBin: fakePrepare },
  );
  rmSync(dir, { recursive: true, force: true });
});

function makeTestBullaKey() {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  const spki = publicKey.export({ format: "der", type: "spki" });
  const rawPub = spki.subarray(spki.length - 32);
  const type = Buffer.from("ssh-ed25519", "ascii");
  const wire = Buffer.alloc(4 + type.length + 4 + rawPub.length);
  wire.writeUInt32BE(type.length, 0);
  type.copy(wire, 4);
  wire.writeUInt32BE(rawPub.length, 4 + type.length);
  rawPub.copy(wire, 4 + type.length + 4);
  return {
    authorizedKey: `ssh-ed25519 ${wire.toString("base64")} test-bulla-auth`,
    privateKey,
  };
}

test("Bulla-attested host actions execute allowlisted Nix commands once and reject replays, wrong sessions, and isolated runs", async () => {
  const dir = mkdtempSync(join(tmpdir(), "tmns-act-"));
  const repo = join(dir, "nix-config");
  mkdirSync(repo);
  const fakeNh = join(dir, "fake-nh");
  const fakeNix = join(dir, "fake-nix");
  writeFileSync(
    fakeNh,
    `#!/bin/sh
printf 'nh:%s|flake=%s|nixcfg=%s\\n' "$*" "$NH_FLAKE" "$NIX_CONFIG"
echo 'nh-err-line' >&2
`,
  );
  writeFileSync(
    fakeNix,
    `#!/bin/sh
printf 'nix:%s\\n' "$*"
`,
  );
  chmodSync(fakeNh, 0o755);
  chmodSync(fakeNix, 0o755);
  const { authorizedKey, privateKey } = makeTestBullaKey();

  const attest = (payload) => {
    const attestation = JSON.stringify(payload);
    const signature = sign(null, Buffer.from(ACTION_SIG_PREFIX + attestation, "utf8"), privateKey).toString("base64");
    return { attestation, signature };
  };

  try {
    await withDaemon(
      async ({ daemon }) => {
        const wrapper = await openLines(daemon.paths.hostCtl);
        await wrapper.call({ ...ATTACH, net: "llm-only", cwd: repo, actionRoots: [repo] });
        await wrapper.call({ ...ATTACH, id: "sess2", token: "tok2", net: "llm-only", cwd: repo, actionRoots: [repo] });
        await wrapper.call({ ...ATTACH, id: "iso1", token: "tokiso", isolated: true, net: "llm-only", cwd: repo, actionRoots: [repo] });

        // Isolated sessions cannot request challenges.
        const isoGuest = await openLines(daemon.paths.guestCtrl, "SESSION iso1 tokiso\n");
        assert.equal((await isoGuest.call({ op: "action-challenge" })).ok, false);

        // Request a challenge nonce for sess1.
        const guest = await openLines(daemon.paths.guestCtrl, SESSION);
        const ch = await guest.call({ op: "action-challenge" });
        assert.equal(ch.ok, true);
        assert.equal(ch.host, "hyperion");
        assert.ok(ch.nonce.length >= 16);

        const signed = attest({
          v: 1,
          host: "hyperion",
          caller: "temenos@hyperion",
          action: "nix-switch",
          args: ["--dry"],
          repo,
          nonce: ch.nonce,
          exp: Math.floor(Date.now() / 1000) + 120,
        });

        // Session 2 cannot hijack Session 1's challenge nonce.
        const stolen = await exchange(
          daemon.paths.guestCtrl,
          `SESSION sess2 tok2\n${JSON.stringify({ op: "run-action", ...signed })}\n`,
        );
        assert.match(stolen, /already-used|unknown/);

        // Session 1 executes the allowlisted command and streams stdout/stderr/exit.
        const output = await exchange(
          daemon.paths.guestCtrl,
          `${SESSION}${JSON.stringify({ op: "run-action", ...signed })}\n`,
        );
        const events = output
          .trim()
          .split("\n")
          .map((l) => JSON.parse(l));
        assert.equal(events[0].event, "started");
        assert.equal(events[0].action, "nix-switch");
        const stdout = events.filter((e) => e.event === "stdout").map((e) => e.data).join("");
        const stderr = events.filter((e) => e.event === "stderr").map((e) => e.data).join("");
        const exit = events.at(-1);
        assert.match(stdout, new RegExp(`nh:darwin switch --dry ${repo.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}`));
        assert.match(stdout, /access-tokens = github\.com=read-token/);
        assert.match(stderr, /nh-err-line/);
        assert.equal(exit.event, "exit");
        assert.equal(exit.ok, true);
        assert.equal(exit.code, 0);

        // Replaying the same signed attestation must be rejected immediately.
        const replay = await exchange(
          daemon.paths.guestCtrl,
          `${SESSION}${JSON.stringify({ op: "run-action", ...signed })}\n`,
        );
        assert.match(replay, /already-used|unknown/);

        // Also test nix-check --no-build.
        const ch2 = await guest.call({ op: "action-challenge" });
        const checkSigned = attest({
          v: 1,
          host: "hyperion",
          caller: "temenos@hyperion",
          action: "nix-check",
          args: ["--no-build"],
          repo,
          nonce: ch2.nonce,
          exp: Math.floor(Date.now() / 1000) + 120,
        });
        const checkOut = await exchange(
          daemon.paths.guestCtrl,
          `${SESSION}${JSON.stringify({ op: "run-action", ...checkSigned })}\n`,
        );
        assert.match(checkOut, /nix:flake check --no-build/);

        await Promise.all([guest.close(), isoGuest.close(), wrapper.close()]);
      },
      {
        bullaPubKey: authorizedKey,
        hostName: "hyperion",
        actionPlatform: "darwin",
        hasFlake: (p) => p === repo,
        nhBin: fakeNh,
        nixBin: fakeNix,
      },
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
