import assert from "node:assert/strict";
import test from "node:test";
import {
  accessFlags,
  addDirProblem,
  blindPolicy,
  classifyCwd,
  DEFAULT_CONFIG,
  deniedOverlap,
  formatNetPolicy,
  formatServiceSpec,
  githubAccess,
  hostOnlyOption,
  isAccessEscalation,
  isBlockedIp,
  isHostAllowed,
  isNetEscalation,
  isOmpSubcommand,
  isServiceAllowed,
  isTrustedNixPrivateHost,
  mergePolicy,
  needsRestart,
  nixEgressPolicy,
  parseCliArgs,
  parseGithubAccess,
  parseNetPolicy,
  parseProjectConfig,
  parseReload,
  parseServiceSpec,
  planMounts,
  sessionBucket,
} from "./policy.mjs";

test("IP filter blocks loopback, RFC1918, Tailscale CGNAT, metadata, and IPv4-mapped IPv6", () => {
  for (const ip of [
    "127.0.0.1",
    "10.0.0.5",
    "100.64.0.1",
    "100.127.255.254",
    "169.254.169.254",
    "172.16.0.1",
    "172.31.255.255",
    "192.168.1.10",
    "0.0.0.0",
    "::1",
    "fe80::1",
    "fc00::1",
    "fd7a:115c:a1e0::1",
    "::ffff:127.0.0.1",
    "::ffff:100.64.1.2",
    "not-an-ip",
  ]) {
    assert.equal(isBlockedIp(ip), true, `expected ${ip} to be blocked`);
  }

  for (const ip of ["1.1.1.1", "8.8.8.8", "100.63.255.254", "100.128.0.1", "2606:4700:4700::1111"]) {
    assert.equal(isBlockedIp(ip), false, `expected ${ip} to be allowed`);
  }
});

test("net policy parsing, matching, and escalation ordering", () => {
  const open = parseNetPolicy("open");
  const llm = parseNetPolicy("llm-only");
  const off = parseNetPolicy("off");
  const allow = parseNetPolicy("allow:api.github.com,*.nixos.org");

  assert.equal(formatNetPolicy(allow), "allow:api.github.com,*.nixos.org");
  assert.equal(isHostAllowed(open, "example.com"), true);
  assert.equal(isHostAllowed(llm, "example.com"), false);
  assert.equal(isHostAllowed(off, "example.com"), false);
  assert.equal(isHostAllowed(allow, "api.github.com"), true);
  assert.equal(isHostAllowed(allow, "cache.nixos.org"), true);
  assert.equal(isHostAllowed(allow, "nixos.org"), false);
  assert.equal(isHostAllowed(allow, "evil-nixos.org"), false);

  assert.equal(isNetEscalation(open, llm), false);
  assert.equal(isNetEscalation(llm, off), false);
  assert.equal(isNetEscalation(llm, open), true);
  assert.equal(isNetEscalation(off, llm), true);
  assert.equal(
    isNetEscalation(parseNetPolicy("allow:a.com"), parseNetPolicy("allow:a.com,b.com")),
    true,
  );
  assert.equal(
    isNetEscalation(parseNetPolicy("allow:a.com,b.com"), parseNetPolicy("allow:a.com")),
    false,
  );

  assert.equal(isAccessEscalation("rw", "off"), false);
  assert.equal(isAccessEscalation("ro", "off"), false);
  assert.equal(isAccessEscalation("off", "ro"), true);
  assert.equal(isAccessEscalation("ro", "ro:all"), true);
  assert.equal(isAccessEscalation("ro:all", "ro"), false);
  assert.equal(isAccessEscalation("ro:all", "rw"), true);
  assert.equal(isAccessEscalation("ro", "rw"), true);
  assert.equal(parseGithubAccess("ro:all"), "ro:all");
});

test("project config refuses characters that could hide a setting from approval", () => {
  const hidden = [
    'github = "rw" #\r    net = "llm-only"',
    'scope = "src" # \u001b[2K',
    'scope = "src" # \u202e',
    '\ufeffscope = "cwd"',
  ];
  for (const text of hidden) assert.throws(() => parseProjectConfig(text), /invisible characters/);
  assert.deepEqual(parseProjectConfig('scope = "cwd"\r\n\tmemory = false # café ✓\r\n'), { scope: "cwd", memory: "off" });
});

test("project config + CLI override precedence", () => {
  const project = parseProjectConfig(`
    # Per-repo sandbox overrides
    scope = "cwd"
    memory = false
    net = "llm-only"
    add = ["~/src/glossa:ro"]
  `);
  assert.equal(project.scope, "cwd");
  assert.equal(project.memory, "off");
  assert.equal(project.net.kind, "llm-only");
  assert.deepEqual(project.add, [{ path: "~/src/glossa", mode: "ro" }]);

  const parsed = parseCliArgs([
    "--memory=ro",
    "--add",
    "~/Downloads/spec.pdf",
    "--",
    "--model",
    "opus",
  ]);
  assert.equal(parsed.command, "run");
  assert.deepEqual(parsed.opts.ompArgs, ["--model", "opus"]);

  const merged = mergePolicy(DEFAULT_CONFIG, project, parsed.opts);
  assert.equal(merged.scope, "cwd");
  assert.equal(merged.memory, "ro");
  assert.equal(merged.net.kind, "llm-only");
  assert.equal(merged.add.length, 2);
});

test("subcommand dispatch and omp's own session directory names", () => {
  assert.deepEqual(parseCliArgs(["net", "llm-only"]), {
    command: "net",
    args: ["llm-only"],
  });
  assert.equal(sessionBucket("/Users/me/src/nix-config", "/Users/me"), "-src-nix-config");
});

test("a launch directory never exposes home or credentials", () => {
  const where = {
    home: "/Users/me",
    roots: ["/Users/me/src", "/Users/me/checkouts", "/Users/me/wiki"],
    denied: ["/Users/me/.ssh/id_*", "/Users/me/.config/gh"],
  };
  const kind = (cwd) => classifyCwd(cwd, where).kind;
  assert.equal(kind("/Users/me/src/pinax"), "shared");
  assert.equal(kind("/Users/me/src"), "shared");
  assert.equal(kind("/Users/me/wiki"), "shared");
  assert.equal(kind("/Users/me/wiki/concepts"), "shared");
  assert.equal(kind("/Users/me/src-old"), "isolated");
  assert.equal(kind("/Users/me/Downloads"), "isolated");
  assert.equal(kind("/Users/me"), "scratch");
  assert.equal(kind("/Users"), "refused");
  assert.equal(kind("/"), "refused");
  assert.equal(kind("/Users/me/.config"), "refused");
  assert.equal(kind("/Users/me/.config/gh/hosts"), "refused");
  assert.equal(deniedOverlap("/Users/me/.ssh/config", where.denied), "/Users/me/.ssh");
});

test("mount plan: one writable repo, guarded git config, wiki only with memory", () => {
  const plan = (over) =>
    planMounts({
      shares: [
        { host: "/h/src", guest: "/host/src" },
        { host: "/h/wiki", guest: "/host/wiki" },
        { host: "/h/Library/Fonts", guest: "/host/fonts" },
      ],
      src: "/h/src",
      wiki: "/h/wiki",
      repo: "/h/src/app",
      scope: "src",
      memory: "rw",
      gitGuards: [{ path: "/h/src/app/.git/config", mode: "ro" }],
      ...over,
    }).map((m) => `${m.mode} ${m.src} ${m.dest}`);

  assert.deepEqual(plan({}), [
    "ro /host/src /h/src",
    "rw /host/src/app /h/src/app",
    "ro /host/src/app/.git/config /h/src/app/.git/config",
    "rw /host/wiki /h/wiki",
  ]);
  assert.deepEqual(plan({ scope: "cwd", memory: "off", gitGuards: [] }), ["rw /host/src/app /h/src/app"]);
  assert.deepEqual(plan({ repo: null, memory: "ro", gitGuards: [] }), [
    "ro /host/src /h/src",
    "ro /host/wiki /h/wiki",
  ]);
  assert.deepEqual(plan({ repo: null, memory: "off", gitGuards: [], fonts: ["/h/Library/Fonts", "/unshared"] }), [
    "ro /host/fonts /h/Library/Fonts",
    "ro /host/src /h/src",
  ]);
  assert.deepEqual(plan({ repo: "/h/wiki", memory: "rw", gitGuards: [] }), [
    "ro /host/src /h/src",
    "rw /host/wiki /h/wiki",
  ]);
  assert.deepEqual(plan({ repo: "/h/wiki", memory: "ro", gitGuards: [] }), [
    "ro /host/src /h/src",
    "ro /host/wiki /h/wiki",
  ]);
  assert.deepEqual(plan({ repo: "/h/wiki", memory: "off", gitGuards: [] }), [
    "ro /host/src /h/src",
    "rw /host/wiki /h/wiki",
  ]);
  assert.deepEqual(plan({ repo: "/h/wiki/concepts", memory: "ro", gitGuards: [] }), [
    "ro /host/src /h/src",
    "ro /host/wiki /h/wiki",
    "rw /host/wiki/concepts /h/wiki/concepts",
  ]);
  assert.throws(() => plan({ adds: [{ path: "/h/Downloads", mode: "ro" }] }), /not shared/);
});

test("the shared Nix daemon is never a way around a restricted session", () => {
  const [open, llm, off] = ["open", "llm-only", "off"].map(parseNetPolicy);
  assert.equal(nixEgressPolicy([open, open]).kind, "open");
  assert.equal(nixEgressPolicy([off]).kind, "off");
  assert.equal(nixEgressPolicy([]).kind, "off");
  for (const mix of [[open, llm], [open, off], [llm]]) {
    assert.equal(isHostAllowed(nixEgressPolicy(mix), "api.github.com"), false);
    assert.equal(isHostAllowed(nixEgressPolicy(mix), "cache.nixos.org"), true);
    assert.equal(isHostAllowed(nixEgressPolicy(mix), "cache.ostrich-rigel.ts.net"), true);
  }
  assert.equal(isTrustedNixPrivateHost("cache.ostrich-rigel.ts.net", 443), true);
  assert.equal(isTrustedNixPrivateHost("cache.ostrich-rigel.ts.net", 80), false);
  assert.equal(isTrustedNixPrivateHost("nineveh.ostrich-rigel.ts.net", 443), false);
});

test("a session started again from its access flags has the same access", () => {
  const add = [{ path: "/Users/me/src/a b", mode: "rw" }, { path: "/Users/me/notes.md", mode: "ro" }];
  const services = [parseServiceSpec("localhost:5432"), parseServiceSpec("15433:amarna.ostrich-rigel.ts.net:5432")];
  for (const access of [
    { memory: "off", net: parseNetPolicy("llm-only"), github: "off", scope: "cwd", isolated: true, darwin: false, add: [], services: [] },
    { memory: "rw", net: parseNetPolicy("allow:a.com,b.com"), github: "ro:all", scope: "src", isolated: false, darwin: true, add, services },
  ]) {
    const { opts } = parseCliArgs(["omp", ...accessFlags(access), "--restore", "chat"]);
    assert.deepEqual(opts.ompArgs, ["--restore", "chat"]);
    // The strictest and the loosest project settings alike give way to the flags.
    for (const project of [
      { memory: "off", net: parseNetPolicy("off"), github: "off", scope: "cwd" },
      { memory: "rw", net: parseNetPolicy("open"), github: "rw" },
    ]) {
      assert.deepEqual(mergePolicy(DEFAULT_CONFIG, project, opts), { ...access, cow: false });
    }
  }
});

test("service specs normalize localhost, validate ports, and merge cleanly", () => {
  const local = parseServiceSpec("localhost:5432");
  assert.deepEqual(local, { host: "127.0.0.1", port: 5432, localPort: 5432 });
  assert.equal(formatServiceSpec(local), "127.0.0.1:5432");
  assert.equal(isServiceAllowed([local], "host.temenos", 5432), true);
  assert.equal(isServiceAllowed([local], "127.0.0.1", 5433), false);

  const mapped = parseServiceSpec("15432:nineveh.ostrich-rigel.ts.net:5432");
  assert.deepEqual(mapped, { host: "nineveh.ostrich-rigel.ts.net", port: 5432, localPort: 15432 });
  assert.equal(formatServiceSpec(mapped), "15432:nineveh.ostrich-rigel.ts.net:5432");
  assert.equal(isServiceAllowed([mapped], "nineveh.ostrich-rigel.ts.net", 5432), true);

  const ipv6 = parseServiceSpec("[::1]:6379");
  assert.deepEqual(ipv6, { host: "::1", port: 6379, localPort: 6379 });
  assert.equal(formatServiceSpec(ipv6), "[::1]:6379");

  for (const bad of ["localhost", "localhost:0", "localhost:99999", "localhost:3128", "8766:localhost:5432", "bad host:80"]) {
    assert.throws(() => parseServiceSpec(bad), bad);
  }

  const project = parseProjectConfig('services = ["localhost:5432"]');
  const cli = parseCliArgs(["--service=127.0.0.1:5432", "--allow-service=amarna.ostrich-rigel.ts.net:8080"]).opts;
  const merged = mergePolicy(DEFAULT_CONFIG, project, cli);
  assert.equal(merged.services.length, 2);
});

test("GitHub is read-only by default, and an isolated session starts without it", () => {
  assert.equal(githubAccess(DEFAULT_CONFIG, false), "ro");
  assert.equal(githubAccess(DEFAULT_CONFIG, true), "off");
  const merged = mergePolicy(DEFAULT_CONFIG, parseProjectConfig('github = "rw"'), parseCliArgs(["--github=ro"]).opts);
  assert.equal(githubAccess(merged, true), "ro");
  assert.throws(() => parseCliArgs(["--github=write"]), /invalid GitHub access/);
});

test("a blind session takes nothing but its own flags, and starts again as the same run", () => {
  const blind = (...argv) => blindPolicy(parseCliArgs(["omp", ...argv]).opts);
  assert.deepEqual(blind("--blind"), {
    ...DEFAULT_CONFIG,
    memory: "off",
    net: { kind: "llm-only" },
    github: "off",
    isolated: true,
    blind: true,
  });
  assert.equal(blind("--blind", "--net=open").net.kind, "open");

  const run = "0123456789ab";
  const flags = accessFlags({ ...blind("--blind"), blind: run });
  assert.equal(flags.includes("--isolated"), false);
  assert.equal(parseCliArgs(["omp", ...flags]).opts.blind, run);
  assert.throws(() => parseCliArgs(["omp", "--blind=../other"]), /invalid blind run/);
});

test("a session on macOS starts again when it gains or loses the open network", () => {
  const [open, llm, off] = ["open", "llm-only", "off"].map(parseNetPolicy);
  assert.equal(needsRestart({ native: true, net: open }, llm), true);
  assert.equal(needsRestart({ native: true, net: off }, open), true);
  assert.equal(needsRestart({ native: true, net: llm }, off), false);
  assert.equal(needsRestart({ native: false, net: open }, off), false);
});

test("a session can ask for one more project, but not for a disguised or wider folder", () => {
  const ask = (value) => parseReload(JSON.stringify({ action: "add-dir", value, resumeSessionId: "01a29c74-baaf" }));
  assert.deepEqual(ask("/Users/me/src/a b"), { resumeId: "01a29c74-baaf", addDir: "/Users/me/src/a b" });
  for (const path of ["src/a", "/src/a\x1b[2K", "/src/a\u009b2K", "/src/\u202eb", undefined]) {
    assert.throws(() => ask(path));
  }
  assert.deepEqual(parseReload('{"action":"net","value":"off","resumeSessionId":"$(x)"}'), {
    resumeId: null,
    net: { kind: "off" },
  });

  const problem = (dir) => addDirProblem(dir, ["/Users/me/src", "/Users/me/checkouts"]);
  assert.equal(problem("/Users/me/src/pinax"), null);
  assert.equal(problem("/Users/me/checkouts/fix"), null);
  for (const dir of ["/Users/me/src", "/Users/me", "/Users/me/src-old/a", "/etc", "/Users/me/src/\u200bpinax"]) {
    assert.notEqual(problem(dir), null);
  }
});

test("a typed omp command keeps omp's own arguments and yields only the sandbox flags", () => {
  const omp = (...argv) => parseCliArgs(["omp", ...argv]);
  assert.equal(omp("status").command, "run");
  assert.deepEqual(omp("status").opts.ompArgs, ["status"]);
  assert.deepEqual(omp("--offline", "--help", "-p", "hi").opts.ompArgs, ["--offline", "--help", "-p", "hi"]);
  assert.deepEqual(omp("-p", "--", "--net=off").opts.ompArgs, ["-p", "--", "--net=off"]);

  const { opts } = omp("--net=off", "--cwd", "/w", "--add-dir=../lib", "--model", "opus");
  assert.equal(opts.net.kind, "off");
  assert.equal(opts.cwd, "/w");
  assert.deepEqual(opts.add, [{ path: "../lib", mode: "rw" }]);
  assert.deepEqual(opts.ompArgs, ["--add-dir", "../lib", "--model", "opus"]);

  assert.equal(hostOnlyOption(["--from-agy"]), "--from-agy");
  assert.equal(hostOnlyOption(["--profile=work"]), "--profile");
  assert.equal(hostOnlyOption(["-p", "--", "--profile"]), undefined);
  assert.equal(isOmpSubcommand(["commit", "--push"]), true);
  assert.equal(isOmpSubcommand(["fix the commit"]), false);
});
