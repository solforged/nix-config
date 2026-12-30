// Decides what temenos sessions may access, and parses its command line and project
// settings. Pure functions: the callers do all file, process, and network work.

import net from "node:net";
import { dirname, join, relative } from "node:path";
import ompCommands from "./omp-commands.json" with { type: "json" };

export const DEFAULT_CONFIG = Object.freeze({
  // Only the project itself. "src" adds the rest of ~/src, for reading.
  scope: "cwd",
  memory: "rw",
  net: Object.freeze({ kind: "open" }),
  // Repo-scoped read-only, except that an isolated session starts without; see githubAccess().
  github: undefined,
  cow: false,
  isolated: false,
  darwin: false,
  add: Object.freeze([]),
  services: Object.freeze([]),
});

export function parseScope(raw) {
  if (raw === "src" || raw === "cwd") return raw;
  throw new Error(`invalid scope "${raw}" (expected "src" or "cwd")`);
}

export function parseMemoryMode(raw) {
  if (raw === "rw" || raw === "ro" || raw === "off") return raw;
  if (raw === "on") return "rw";
  throw new Error(`invalid memory mode "${raw}" (expected "rw", "ro", or "off")`);
}

export function parseGithubAccess(raw) {
  if (raw === "rw" || raw === "ro:all" || raw === "ro" || raw === "off") return raw;
  throw new Error(`invalid GitHub access "${raw}" (expected "rw", "ro:all", "ro", or "off")`);
}

// An isolated session sees one directory and nothing else of the user's, unless told to.
export function githubAccess({ github }, isolated) {
  return github ?? (isolated ? "off" : "ro");
}

export function parseNetPolicy(raw) {
  if (raw === "open") return { kind: "open" };
  if (raw === "llm-only" || raw === "walled") return { kind: "llm-only" };
  if (raw === "off" || raw === "none") return { kind: "off" };

  const prefix = raw.startsWith("allow:")
    ? "allow:"
    : raw.startsWith("allowlist:")
      ? "allowlist:"
      : null;
  if (prefix) {
    const hosts = raw
      .slice(prefix.length)
      .split(",")
      .map((h) => h.trim().toLowerCase().replace(/\.+$/, ""))
      .filter(Boolean);
    if (hosts.length === 0) {
      throw new Error(`allowlist net policy requires at least one host: "${raw}"`);
    }
    for (const h of hosts) {
      if (!/^(\*\.)?[a-z0-9-]+(\.[a-z0-9-]+)*$/.test(h)) {
        throw new Error(`invalid allowlist host pattern "${h}"`);
      }
    }
    return { kind: "allowlist", hosts };
  }

  throw new Error(
    `invalid net policy "${raw}" (expected "open", "llm-only", "off", or "allow:<host,...>")`,
  );
}

export function formatNetPolicy(policy) {
  if (policy.kind === "allowlist") return `allow:${policy.hosts.join(",")}`;
  return policy.kind;
}

const isBlindRun = (id) => /^[a-f0-9]{12}$/.test(id);

// What a blind session gets: the project, a model, and only what its own command line adds.
// The project's settings do not count, because they are not part of what is being tested.
export function blindPolicy(cli) {
  return {
    ...DEFAULT_CONFIG,
    memory: "off",
    net: cli.net ?? { kind: "llm-only" },
    github: cli.github ?? "off",
    cow: Boolean(cli.cow),
    isolated: true,
    blind: cli.blind,
    add: cli.add,
    services: cli.services ?? [],
  };
}

// Memory and GitHub access share an ordered rank (`off < ro < ro:all < rw`).
const ACCESS_RANK = { off: 0, ro: 1, "ro:all": 2, rw: 3 };
const NET_RANK = { off: 0, "llm-only": 1, allowlist: 2, open: 3 };

export function isAccessEscalation(fromMode, toMode) {
  return ACCESS_RANK[toMode] > ACCESS_RANK[fromMode];
}

export function isNetEscalation(fromPolicy, toPolicy) {
  if (NET_RANK[toPolicy.kind] > NET_RANK[fromPolicy.kind]) return true;
  if (NET_RANK[toPolicy.kind] < NET_RANK[fromPolicy.kind]) return false;
  if (fromPolicy.kind === "allowlist" && toPolicy.kind === "allowlist") {
    return toPolicy.hosts.some((h) => !hostMatchesAllowlist(h.replace(/^\*\./, "a."), fromPolicy.hosts));
  }
  return false;
}

export function hostMatchesAllowlist(host, patterns) {
  const normalized = host.trim().toLowerCase().replace(/\.+$/, "");
  if (!normalized) return false;
  for (const pattern of patterns) {
    if (pattern.startsWith("*.")) {
      const suffix = pattern.slice(1); // ".example.com"
      if (normalized.endsWith(suffix) && normalized.length > suffix.length) {
        return true;
      }
    } else if (normalized === pattern) {
      return true;
    }
  }
  return false;
}

// Whether a session on the host itself has to start again for this change. "open" is the
// host's own network there; for anything less, only the daemon's proxy is in reach.
export function needsRestart(session, nextNet) {
  return Boolean(session.native) && (session.net.kind === "open") !== (nextNet.kind === "open");
}

export function isHostAllowed(policy, host) {
  if (policy.kind === "open") return true;
  if (policy.kind === "llm-only" || policy.kind === "off") return false;
  if (policy.kind === "allowlist") return hostMatchesAllowlist(host, policy.hosts);
  return false;
}

// Hosts the guest's Nix daemon may reach while any session is restricted.
export const NIX_TRUSTED_PRIVATE_HOSTS = Object.freeze(["cache.ostrich-rigel.ts.net"]);
const NIX_CACHE_HOSTS = [...NIX_TRUSTED_PRIVATE_HOSTS, "cache.nixos.org", "cache.numtide.com"];

export function isTrustedNixPrivateHost(host, port = 443) {
  const normalized = String(host || "").trim().toLowerCase().replace(/\.+$/, "");
  return port === 443 && NIX_TRUSTED_PRIVATE_HOSTS.includes(normalized);
}

const RESERVED_SERVICE_PORTS = new Set([3128, 8766]);

function normalizeServiceHost(raw) {
  const h = raw.trim().toLowerCase().replace(/\.+$/, "");
  if (h === "localhost" || h === "host.temenos") return "127.0.0.1";
  return h;
}

// Parses an explicit host or tailnet service grant (`host:port` or `localPort:host:port`,
// with `[ipv6]:port` for IPv6 literals).
export function parseServiceSpec(raw) {
  const text = String(raw || "").trim();
  let localPort;
  let rest = text;
  const leading = /^(\d+):(.+)$/.exec(rest);
  if (leading && leading[2].includes(":")) {
    localPort = Number(leading[1]);
    rest = leading[2];
  }
  let host;
  let portStr;
  if (rest.startsWith("[")) {
    const close = rest.indexOf("]:");
    if (close === -1) throw new Error(`invalid service spec "${raw}" (expected [host]:port)`);
    host = rest.slice(1, close).toLowerCase();
    portStr = rest.slice(close + 2);
    if (net.isIP(host) !== 6) throw new Error(`invalid IPv6 host in service spec "${raw}"`);
  } else {
    const idx = rest.lastIndexOf(":");
    if (idx <= 0) throw new Error(`invalid service spec "${raw}" (expected host:port)`);
    host = normalizeServiceHost(rest.slice(0, idx));
    portStr = rest.slice(idx + 1);
    if (!net.isIP(host) && !/^[a-z0-9-]+(\.[a-z0-9-]+)*$/.test(host)) {
      throw new Error(`invalid host in service spec "${raw}"`);
    }
  }
  if (!/^\d+$/.test(portStr)) throw new Error(`invalid port in service spec "${raw}"`);
  const port = Number(portStr);
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error(`invalid port in service spec "${raw}"`);
  }
  const bound = localPort ?? port;
  if (!Number.isInteger(bound) || bound < 1 || bound > 65535 || RESERVED_SERVICE_PORTS.has(bound)) {
    throw new Error(`invalid local port ${bound} in service spec "${raw}"`);
  }
  return { host, port, localPort: bound };
}

export function formatServiceSpec({ host, port, localPort }) {
  const addr = host.includes(":") ? `[${host}]` : host;
  return localPort && localPort !== port ? `${localPort}:${addr}:${port}` : `${addr}:${port}`;
}

export function isServiceAllowed(services, host, port) {
  if (!Array.isArray(services) || services.length === 0) return false;
  const targetHost = normalizeServiceHost(String(host || "").replace(/^\[|\]$/g, ""));
  return services.some((s) => normalizeServiceHost(s.host) === targetHost && s.port === port);
}

// One Nix daemon serves every session, so a build must not be a way around a
// restricted session's policy: anything short of "all open" gets binary caches only.
export function nixEgressPolicy(sessionPolicies) {
  if (sessionPolicies.every((p) => p.kind === "off")) return { kind: "off" };
  if (sessionPolicies.every((p) => p.kind === "open")) return { kind: "open" };
  return { kind: "allowlist", hosts: NIX_CACHE_HOSTS };
}

// What a session learns from the gateway's usage reports: how much of each limit is left,
// not whose accounts they are. It names the fields to pass on, so new ones stay out.
export function guestUsage(reports) {
  return reports.map(({ provider, limits }) => ({
    provider,
    limits: limits.map(({ label, status, amount, window }) => ({
      label,
      status,
      usedFraction: usedFraction(amount),
      resetsAt: window?.resetsAt,
    })),
  }));
}

// Providers report a limit as fractions, as counts, or only as what remains.
function usedFraction({ usedFraction, used, limit, remainingFraction }) {
  if (usedFraction !== undefined) return usedFraction;
  if (used !== undefined && limit) return used / limit;
  return remainingFraction === undefined ? undefined : 1 - remainingFraction;
}

export function isWithin(path, root) {
  const rel = relative(root, path);
  return rel === "" || (rel !== ".." && !rel.startsWith("../"));
}

// The first denied path that `path` would expose: one it sits inside, or one it contains.
// Denied globs such as `~/.ssh/id_*` protect the whole directory.
export function deniedOverlap(path, denied) {
  return denied
    .map((d) => (d.includes("*") ? dirname(d) : d))
    .find((d) => isWithin(path, d) || isWithin(d, path));
}

// How a launch directory is shared:
//   shared   - under a root the warm VM already mounts
//   scratch  - the home directory itself: an empty home, never the real one
//   isolated - anywhere else: a dedicated VM that mounts only that directory
//   refused  - would expose credentials or the whole home directory
export function classifyCwd(cwd, { home, roots, denied }) {
  if (cwd === home) return { kind: "scratch" };
  if (isWithin(home, cwd)) return { kind: "refused", exposes: home };
  const exposes = deniedOverlap(cwd, denied);
  if (exposes) return { kind: "refused", exposes };
  return { kind: roots.some((root) => isWithin(cwd, root)) ? "shared" : "isolated" };
}

// omp's own bucket name for a project under home (`-src-foo`), so sandboxed and
// host sessions of one project share their history.
export function sessionBucket(cwd, home) {
  return `-${relative(home, cwd).replaceAll("/", "-")}`;
}

// Ordered bind mounts for one session. Destinations equal host paths, so paths in
// transcripts, links, and error messages mean the same thing on both sides.
//   shares: [{ host, guest }] roots mounted in the VM
//   repo:   writable project root, or null for a scratch session
//   gitGuards: host paths inside writable repos that host git would execute from
export function planMounts({ shares, src, wiki, repo, scope, memory, fonts = [], adds = [], gitGuards = [] }) {
  const toGuest = (path) => {
    const share = shares.find((s) => isWithin(path, s.host));
    return share ? join(share.guest, relative(share.host, path)) : null;
  };
  const mounts = [];
  const mount = (path, mode) => {
    const guest = toGuest(path);
    if (guest === null) throw new Error(`not shared with the VM: ${path}`);
    mounts.push({ src: guest, dest: path, mode });
  };

  const repoInWiki = Boolean(repo && wiki && isWithin(repo, wiki));
  for (const dir of fonts) if (toGuest(dir)) mount(dir, "ro");
  if (scope === "src" && toGuest(src)) mount(src, "ro");
  if (repoInWiki) {
    if (memory !== "off" && toGuest(wiki) && repo !== wiki) mount(wiki, memory);
    mount(repo, repo === wiki && memory === "ro" ? "ro" : "rw");
  } else if (repo) {
    mount(repo, "rw");
  }
  for (const add of adds) mount(add.path, add.mode);
  for (const guard of gitGuards) mount(guard.path, guard.mode);
  if (memory !== "off" && toGuest(wiki) && !repoInWiki) mount(wiki, memory);
  return mounts;
}

function parseIpv4Octets(ip) {
  const parts = ip.split(".");
  if (parts.length !== 4) return null;
  const nums = parts.map((p) => Number(p));
  if (nums.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) return null;
  return nums;
}

function isBlockedIpv4(octets) {
  const [a, b] = octets;
  if (a === 0) return true; // 0.0.0.0/8 unspecified
  if (a === 10) return true; // 10.0.0.0/8 RFC1918
  if (a === 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 Tailscale / CGNAT
  if (a === 127) return true; // 127.0.0.0/8 loopback
  if (a === 169 && b === 254) return true; // 169.254.0.0/16 link-local & cloud metadata
  if (a === 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12 RFC1918
  if (a === 192 && b === 168) return true; // 192.168.0.0/16 RFC1918
  if (a >= 224) return true; // multicast + reserved
  return false;
}

function expandIpv6(ip) {
  // Handle IPv4-embedded suffix (e.g. ::ffff:127.0.0.1).
  const lower = ip.toLowerCase().split("%")[0];
  const lastColon = lower.lastIndexOf(":");
  let normalized = lower;
  if (lastColon !== -1 && lower.slice(lastColon + 1).includes(".")) {
    const octets = parseIpv4Octets(lower.slice(lastColon + 1));
    if (!octets) return null;
    const hi = ((octets[0] << 8) | octets[1]).toString(16);
    const lo = ((octets[2] << 8) | octets[3]).toString(16);
    normalized = `${lower.slice(0, lastColon)}:${hi}:${lo}`;
  }

  const sides = normalized.split("::");
  if (sides.length > 2) return null;
  const left = sides[0] ? sides[0].split(":") : [];
  const right = sides.length === 2 && sides[1] ? sides[1].split(":") : [];
  const missing = 8 - (left.length + right.length);
  if (sides.length === 1 && missing !== 0) return null;
  if (missing < 0) return null;

  const groups = [...left, ...Array(missing).fill("0"), ...right];
  if (groups.length !== 8) return null;
  const words = groups.map((g) => Number.parseInt(g, 16));
  if (words.some((w) => Number.isNaN(w) || w < 0 || w > 0xffff)) return null;
  return words;
}

export function isBlockedIp(rawIp) {
  const ip = rawIp.trim().replace(/^\[|\]$/g, "");
  const kind = net.isIP(ip);
  if (kind === 4) {
    const octets = parseIpv4Octets(ip);
    return !octets || isBlockedIpv4(octets);
  }
  if (kind === 6) {
    const words = expandIpv6(ip);
    if (!words) return true;
    const allZero = words.every((w) => w === 0);
    if (allZero) return true; // ::
    const isLoopback = words.slice(0, 7).every((w) => w === 0) && words[7] === 1;
    if (isLoopback) return true; // ::1
    // IPv4-mapped ::ffff:0:0/96
    const isV4Mapped =
      words.slice(0, 5).every((w) => w === 0) && words[5] === 0xffff;
    if (isV4Mapped) {
      const octets = [
        (words[6] >> 8) & 0xff,
        words[6] & 0xff,
        (words[7] >> 8) & 0xff,
        words[7] & 0xff,
      ];
      return isBlockedIpv4(octets);
    }
    if ((words[0] & 0xfe00) === 0xfc00) return true; // fc00::/7 ULA
    if ((words[0] & 0xffc0) === 0xfe80) return true; // fe80::/10 link-local
    if ((words[0] & 0xff00) === 0xff00) return true; // ff00::/8 multicast
    return false;
  }
  // Fail closed on unparsable addresses.
  return true;
}

export function parseAddSpec(raw) {
  const idx = raw.lastIndexOf(":");
  if (idx > 0 && (raw.slice(idx + 1) === "ro" || raw.slice(idx + 1) === "rw")) {
    return { path: raw.slice(0, idx), mode: raw.slice(idx + 1) };
  }
  return { path: raw, mode: "ro" };
}

// Whether a path shows on a terminal as what it is, without control or invisible characters.
const isPlain = (path) => /^\/\P{C}*$/u.test(path);

// The guest's request to start its session again with other access. The guest writes this,
// so whatever widens access is still asked about on the host.
export function parseReload(text) {
  const { action, value, resumeSessionId } = JSON.parse(text);
  const resumeId = /^[0-9a-zA-Z-]{8,64}$/.test(resumeSessionId ?? "") ? resumeSessionId : null;
  if (action === "memory") return { resumeId, memory: parseMemoryMode(String(value)) };
  if (action === "github") return { resumeId, github: parseGithubAccess(String(value)) };
  if (action === "add-dir") {
    if (!isPlain(String(value))) throw new Error("invalid folder in the session's request");
    return { resumeId, addDir: String(value) };
  }
  return { resumeId, net: parseNetPolicy(String(value)) };
}

// Why a running session cannot be allowed to change `dir`, a real path, or null if it can.
// A root itself would open every project, with the hooks that git runs on the host.
export function addDirProblem(dir, roots) {
  if (!isPlain(dir)) return "that folder's name has invisible characters";
  if (roots.some((root) => dir !== root && isWithin(dir, root))) return null;
  return `only folders inside ${roots.join(" or ")} can be made writable`;
}

function stripTomlComment(line) {
  let inQuote = false;
  let escaped = false;
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (ch === "\\" && inQuote) {
      escaped = true;
      continue;
    }
    if (ch === '"') {
      inQuote = !inQuote;
      continue;
    }
    if (ch === "#" && !inQuote) return line.slice(0, i);
  }
  return line;
}

function parseTomlValue(raw) {
  const trimmed = raw.trim();
  if (trimmed === "true") return true;
  if (trimmed === "false") return false;
  if (trimmed.startsWith('"') && trimmed.endsWith('"')) {
    return JSON.parse(trimmed);
  }
  if (trimmed.startsWith("[") && trimmed.endsWith("]")) {
    const inner = trimmed.slice(1, -1).trim();
    if (!inner) return [];
    return inner.split(",").map((item) => parseTomlValue(item));
  }
  throw new Error(`unsupported TOML value: ${trimmed}`);
}

// Parses a focused flat TOML config (.temenos.toml) into validated overrides.
export function parseProjectConfig(text) {
  // A project's settings are shown for approval, so nothing in them may move the cursor or
  // stay unseen.
  if (/[^\P{C}\n\t]/u.test(text.replace(/\r\n/g, "\n"))) {
    throw new Error("config has control or invisible characters, which could hide a setting");
  }
  const out = {};
  for (const rawLine of text.split(/\r?\n/)) {
    const line = stripTomlComment(rawLine).trim();
    if (!line) continue;
    const eq = line.indexOf("=");
    if (eq === -1) throw new Error(`malformed config line: ${line}`);
    const key = line.slice(0, eq).trim();
    const value = parseTomlValue(line.slice(eq + 1));

    switch (key) {
      case "scope":
        out.scope = parseScope(String(value));
        break;
      case "memory":
        out.memory =
          typeof value === "boolean"
            ? value
              ? "rw"
              : "off"
            : parseMemoryMode(String(value));
        break;
      case "net":
        out.net = parseNetPolicy(String(value));
        break;
      case "github":
        out.github = parseGithubAccess(String(value));
        break;
      case "cow":
      case "isolated":
      case "darwin":
        if (typeof value !== "boolean") {
          throw new Error(`${key} must be a boolean`);
        }
        out[key] = value;
        break;
      case "add":
        if (!Array.isArray(value)) throw new Error("add must be a string array");
        out.add = value.map((v) => parseAddSpec(String(v)));
        break;
      case "services":
        if (!Array.isArray(value)) throw new Error("services must be a string array");
        out.services = value.map((v) => parseServiceSpec(String(v)));
        break;
      default:
        throw new Error(`unknown config key "${key}"`);
    }
  }
  return out;
}

// omp options that work on files only the host has.
const HOST_ONLY_OPTIONS = ["--alias", "--export", "--from-agy", "--from-claude", "--from-codex", "--profile"];

export function hostOnlyOption(ompArgs) {
  const end = ompArgs.indexOf("--");
  return (end === -1 ? ompArgs : ompArgs.slice(0, end))
    .map((arg) => arg.split("=")[0])
    .find((name) => HOST_ONLY_OPTIONS.includes(name));
}

// omp accepts a config overlay when it starts a session, not before a subcommand.
export function isOmpSubcommand(ompArgs) {
  return ompCommands.sandbox.includes(ompArgs[0]);
}

const SUBCOMMANDS = new Set([
  "in",
  "net",
  "github",
  "shell",
  "up",
  "stop",
  "retire",
  "status",
  "prepare",
  "doctor",
]);

export function parseCliArgs(argv) {
  if (argv.length > 0 && SUBCOMMANDS.has(argv[0])) {
    return { command: argv[0], args: argv.slice(1) };
  }
  // `temenos omp ...` is what a typed `omp ...` runs: its arguments are omp's own,
  // apart from the sandbox flags.
  return argv[0] === "omp" ? parseLaunch(argv.slice(1), true) : parseLaunch(argv, false);
}

function parseLaunch(argv, asOmp) {
  const opts = {
    cwd: undefined,
    scope: undefined,
    memory: undefined,
    net: undefined,
    github: undefined,
    cow: undefined,
    isolated: undefined,
    darwin: undefined,
    blind: undefined,
    add: [],
    services: [],
    ompArgs: [],
  };

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--") {
      opts.ompArgs.push(...argv.slice(asOmp ? i : i + 1));
      break;
    }
    if (!asOmp && (arg === "-h" || arg === "--help")) {
      return { command: "help", args: [] };
    }
    if (arg === "--no-memory") {
      opts.memory = "off";
    } else if (arg === "--memory") {
      opts.memory = "rw";
    } else if (arg.startsWith("--memory=")) {
      opts.memory = parseMemoryMode(arg.slice("--memory=".length));
    } else if (arg === "--scope") {
      opts.scope = parseScope(argv[++i] ?? "");
    } else if (arg.startsWith("--scope=")) {
      opts.scope = parseScope(arg.slice("--scope=".length));
    } else if (arg === "--net") {
      opts.net = parseNetPolicy(argv[++i] ?? "");
    } else if (arg.startsWith("--net=")) {
      opts.net = parseNetPolicy(arg.slice("--net=".length));
    } else if (arg.startsWith("--github=")) {
      opts.github = parseGithubAccess(arg.slice("--github=".length));
    } else if (arg === "--walled") {
      opts.net = { kind: "llm-only" };
    } else if (arg === "--cow") {
      opts.cow = true;
    } else if (arg === "--isolated") {
      opts.isolated = true;
    } else if (arg === "--blind") {
      opts.blind = true;
    } else if (arg.startsWith("--blind=")) {
      opts.blind = arg.slice("--blind=".length);
      if (!isBlindRun(opts.blind)) throw new Error(`invalid blind run "${opts.blind}"`);
    } else if (arg === "--darwin") {
      opts.darwin = true;
    } else if (arg === "--add") {
      const val = argv[++i];
      if (!val) throw new Error("--add requires a path");
      opts.add.push(parseAddSpec(val));
    } else if (arg.startsWith("--add=")) {
      opts.add.push(parseAddSpec(arg.slice("--add=".length)));
    } else if (arg === "--service" || arg === "--allow-service") {
      const val = argv[++i];
      if (!val) throw new Error(`${arg} requires host:port`);
      opts.services.push(parseServiceSpec(val));
    } else if (arg.startsWith("--service=")) {
      opts.services.push(parseServiceSpec(arg.slice("--service=".length)));
    } else if (arg.startsWith("--allow-service=")) {
      opts.services.push(parseServiceSpec(arg.slice("--allow-service=".length)));
    } else if (arg === "--cwd" || arg.startsWith("--cwd=")) {
      opts.cwd = arg === "--cwd" ? argv[++i] : arg.slice("--cwd=".length);
    } else if (arg === "--add-dir" || arg.startsWith("--add-dir=")) {
      // An omp workspace directory has to be shared with the session as well.
      const path = arg === "--add-dir" ? argv[++i] : arg.slice("--add-dir=".length);
      if (!path) throw new Error("--add-dir requires a path");
      opts.add.push({ path, mode: "rw" });
      opts.ompArgs.push("--add-dir", path);
    } else {
      opts.ompArgs.push(arg);
    }
  }

  return { command: "run", opts };
}

// The flags that start a session again with exactly the access it has now. They are all
// spelled out, so a default or project setting that changes later cannot widen it.
export function accessFlags({ memory, net, github, scope, isolated, darwin, blind, add, services = [] }) {
  return [
    `--memory=${memory}`,
    `--net=${formatNetPolicy(net)}`,
    ...(github ? [`--github=${github}`] : []),
    `--scope=${scope}`,
    ...(blind ? [`--blind=${blind}`] : isolated ? ["--isolated"] : []),
    ...(darwin ? ["--darwin"] : []),
    ...add.map(({ path, mode }) => `--add=${path}:${mode}`),
    ...services.map((svc) => `--service=${formatServiceSpec(svc)}`),
  ];
}

function dedupServices(list) {
  const seen = new Set();
  const out = [];
  for (const svc of list) {
    const key = `${svc.localPort}:${svc.host}:${svc.port}`;
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(svc);
  }
  return out;
}

export function mergePolicy(base, projectOverrides, cliOverrides) {
  return {
    scope: cliOverrides.scope ?? projectOverrides.scope ?? base.scope,
    memory: cliOverrides.memory ?? projectOverrides.memory ?? base.memory,
    net: cliOverrides.net ?? projectOverrides.net ?? base.net,
    github: cliOverrides.github ?? projectOverrides.github ?? base.github,
    cow: cliOverrides.cow ?? projectOverrides.cow ?? base.cow,
    isolated: cliOverrides.isolated ?? projectOverrides.isolated ?? base.isolated,
    darwin: cliOverrides.darwin ?? projectOverrides.darwin ?? base.darwin,
    add: [...(base.add || []), ...(projectOverrides.add || []), ...(cliOverrides.add || [])],
    services: dedupServices([
      ...(base.services || []),
      ...(projectOverrides.services || []),
      ...(cliOverrides.services || []),
    ]),
  };
}
