#!/usr/bin/env bun
// Host CLI and VM orchestrator for temenos. Runs on Bun for its built-in pty support.
// One warm NixOS microVM (vfkit on Darwin, cloud-hypervisor on Linux) serves every
// session. After an update, new sessions get a new one beside it, and it stops once its
// last session ends. The host decides what a session may see and writes that down as an
// ordered mount plan; the guest only applies it. The programs and dotfiles of sessions
// are delivered into the running VM, so changing those needs no new one. Also: live bring-in (`temenos in`), live
// network switching (`temenos net`), ephemeral `--isolated` and `--blind` microVMs, and
// `--darwin` sessions on macOS itself, under nono.

import { execFileSync, spawn, spawnSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import {
  appendFileSync,
  chmodSync,
  closeSync,
  copyFileSync,
  cpSync,
  existsSync,
  lstatSync,
  mkdirSync,
  openSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  symlinkSync,
  truncateSync,
  utimesSync,
  writeFileSync,
} from "node:fs";
import net from "node:net";
import { homedir, platform } from "node:os";
import { basename, dirname, join, parse, relative, resolve } from "node:path";
import { findDependencyDirs } from "./deps.mjs";
import { findNestedGit, includedConfigs, submoduleGitDirs } from "./git-dirs.mjs";
import { parseGithubRepoUrl } from "./github.mjs";
import { escapePath, PasteFilter, pastedPaths } from "./paste.mjs";
import { WEB_PORTS } from "./ports.mjs";
import { startRelays } from "./relay.mjs";
import { forgetCommand, resumeCommand, SessionOutput } from "./resume.mjs";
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
  isNetEscalation,
  isOmpSubcommand,
  isWithin,
  mergePolicy,
  parseCliArgs,
  parseGithubAccess,
  parseNetPolicy,
  parseProjectConfig,
  parseReload,
  planMounts,
  sessionBucket,
} from "./policy.mjs";

// Kept out of the environment of everything started from here; see resume.mjs.
const RESUME_TOKEN = process.stdin.isTTY && process.stdout.isTTY ? process.env.OSC7577_TOKEN : undefined;
delete process.env.OSC7577_TOKEN;

const HOME = homedir();
const IS_DARWIN = platform() === "darwin";
const STATE_DIR = process.env.TEMENOS_STATE_DIR || join(HOME, ".local", "state", "temenos");
const RUN_DIR = process.env.TEMENOS_RUN_DIR || join(STATE_DIR, "r");
const CONFIG_DIR = join(STATE_DIR, "config");
const PORTAL_DIR = join(STATE_DIR, "portal");
// Transcripts of memory-off and isolated sessions stay out of host session directories.
const PRIVATE_SESSIONS_DIR = join(STATE_DIR, "sessions");
const NATIVE_DIR = join(STATE_DIR, "darwin");
const NATIVE_CACHES_DIR = join(STATE_DIR, "darwin-caches");
const NATIVE_PROFILES_DIR = join(STATE_DIR, "darwin-profiles");
const HOST_SESSIONS_DIR = join(HOME, ".omp", "agent", "sessions");
const VMS_DIR = join(STATE_DIR, "vms");
const FONTS_MIRROR_DIR = join(STATE_DIR, "fonts");
const DISKS = ["nix-rw.img", "cache.img"];
const GUEST_LINK = join(STATE_DIR, "guest");
const PROFILE_LINK = join(STATE_DIR, "profile");
const FILES_LINK = join(STATE_DIR, "files");
// A Nix disk that holds the image's session programs and nothing else, for isolated VMs.
const SEEDS_DIR = join(STATE_DIR, "seeds");
// The image, programs, and dotfiles this CLI was built with, and the drvs that build them.
const GUEST_IMAGE = process.env.TEMENOS_GUEST_IMAGE || "";
const GUEST_IMAGE_DRV = process.env.TEMENOS_GUEST_IMAGE_DRV || "";
const GUEST_PROFILE = process.env.TEMENOS_GUEST_PROFILE || "";
const GUEST_PROFILE_DRV = process.env.TEMENOS_GUEST_PROFILE_DRV || "";
const GUEST_FILES = process.env.TEMENOS_GUEST_FILES || "";
const GUEST_FILES_DRV = process.env.TEMENOS_GUEST_FILES_DRV || "";
const KEEP_WARM = process.env.TEMENOS_KEEP_WARM === "true";
const DEFAULT_NIX_RW_MB = 49152;
const DEFAULT_CACHE_MB = 131072;
const FONT_EXT_RE = /\.(ttf|otf|ttc|otc|woff2?|dfont)$/i;
const SRC = join(HOME, "src");
const CHECKOUTS = join(HOME, "checkouts");
const OVNFS_STATE = join(HOME, ".local", "state", "ovnfs");
const WIKI = process.env.TEMENOS_WIKI || join(HOME, "wiki");
// The user's installed fonts. Those of macOS itself are not licensed for use elsewhere.
const USER_FONTS = IS_DARWIN ? join(HOME, "Library", "Fonts") : join(HOME, ".local", "share", "fonts");
const SYSTEM_FONTS = "/Library/Fonts";
// Never shared, whatever directory a session starts in or asks to bring in.
const DENIED = [
  ...(process.env.TEMENOS_DENIED || "").split(":").filter(Boolean),
  join(HOME, ".ssh"),
  join(HOME, ".omp"),
  STATE_DIR,
];
const AGENTS = process.env.TEMENOS_AGENTS || "";
const VFKIT_BIN = process.env.TEMENOS_VFKIT_BIN || "vfkit";
const CH_BIN = process.env.TEMENOS_CH_BIN || "cloud-hypervisor";
const VIRTIOFSD_BIN = process.env.TEMENOS_VIRTIOFSD_BIN || "virtiofsd";
const MKFS_EXT4_BIN = process.env.TEMENOS_MKFS_EXT4_BIN || "mkfs.ext4";
const SOCAT_BIN = process.env.TEMENOS_SOCAT_BIN || "socat";
const VSOCK_CONNECT_BIN = process.env.TEMENOS_VSOCK_CONNECT_BIN || "temenos-vsock-connect";
const SSH_BIN = process.env.TEMENOS_SSH_BIN || "ssh";
const SSH_KEYGEN_BIN = process.env.TEMENOS_SSH_KEYGEN_BIN || "ssh-keygen";
const DAEMON_BIN = process.env.TEMENOS_DAEMON_BIN || "temenos-daemon";
const NONO_BIN = process.env.TEMENOS_NONO_BIN || "nono";
const NONO_PROFILE = process.env.TEMENOS_NONO_PROFILE || "";
const OMP_BIN = process.env.TEMENOS_OMP_BIN || "omp";
const GATEWAY_PORT = Number(process.env.TEMENOS_GATEWAY_PORT || "8766");
const VM_VCPU = Number(process.env.TEMENOS_VCPU || "0");
const VM_MEM = Number(process.env.TEMENOS_MEM || "0");
const RELOAD_EXIT_CODE = 42;
// Where a session finds the model gateway on its own localhost. Not a port in WEB_PORTS,
// which projects use themselves.
const SESSION_GATEWAY_PORT = 8766;
const GIT_NOTE = `Every Git repository that was in the project when the session started has read-only settings and hooks. Commands that change those fail there (\`git config\`, \`git remote add\`, \`git push -u\`), and so does deleting such a repository: ask the user to do it.`;
const GITHUB_NOTE = `\`gh\` and \`git\` reach GitHub as the user, through the user's machine. \`$TEMENOS_GITHUB\` says how far at the start of the session: with "ro" they can read this repository (public repositories still work unauthenticated; reading a different private repository needs \`/temenos github ro:all\`), and any write fails with a 403 or "Resource not accessible". When you need to push, open a pull request, or comment, say so and ask the user to type \`/temenos github rw\`. Commits stay unsigned by default; when signing is requested, \`git sign\` / \`bulla git-sign\` routes through the host's Bulla approval bridge.`;
const HOST_ACTION_NOTE = `For host-side Nix checks, builds, or switches (\`nix flake check\`, \`nh darwin/os build\`, \`nh darwin/os switch\`), run \`temenos-host nix-check [--no-build]\`, \`temenos-host nix-build\`, or \`temenos-host nix-switch [--dry]\` (pass \`--summary "..."\` to describe why). Each invocation requests a single-use Bulla passkey tap from the user before executing on the host.`;
const DEV_SHELL_NOTE = `The project's cached dev shell loads automatically when it has an \`.envrc\`, refreshes in the background without blocking startup, and \`direnv exec . <cmd>\` works without approval after flake changes.`;
const SCOPE_NOTE = `Of the user's projects you see only this one and those they added. When you need another, say what for and ask the user to type \`/add-dir ~/src/<name>\`: they decide whether you can read it or also change it. The conversation goes on afterwards.`;
const VM_NOTES = [
  `This session runs in a sandbox on the user's machine. While its network policy is "open", a web server listening on one of these ports opens in the user's browser at the same localhost address: ${WEB_PORTS}. Use one of them for anything the user should see, and give them the plain link. Other ports stay inside the sandbox. If the port is already in use on the user's machine, you are told which one replaces it there.`,
  `Installed dependencies are separate here: each \`node_modules\` and \`.venv\` in the project is the sandbox's own Linux copy, kept between sessions, and the user's machine has its own that you cannot see. A new copy starts empty, so run the project's install command (\`bun install\`, \`npm ci\`, \`uv sync\`) when something is missing. These directories are mount points: empty one with \`find node_modules -mindepth 1 -delete\`, because removing the directory itself fails. When you change which dependencies a project uses, tell the user to run the install on their machine too. Cargo builds into \`$CARGO_TARGET_DIR\`, not \`target\`.`,
  `Workstation fonts and dereferenced copies of the user's installed fonts are available read-only (at /run/temenos-fonts), and the browser here uses them. Many are licensed to the user alone: check a font's license before you copy its file into a project. Operating-system fonts that ship with macOS itself are excluded.`,
];
const NATIVE_NOTE = `This session runs on the user's Mac itself, but may only change this project and read the system's tools. Anything else fails with "Operation not permitted". That is the sandbox: say what you need instead of working around it.`;

// What an agent is told about where it runs.
function sandboxNote({ native, scope }) {
  const notes = [
    ...(native ? [NATIVE_NOTE] : VM_NOTES),
    ...(scope === "cwd" ? [SCOPE_NOTE] : []),
    DEV_SHELL_NOTE,
    GIT_NOTE,
    GITHUB_NOTE,
    ...(native ? [] : [HOST_ACTION_NOTE]),
  ];
  return `\n# Sandbox\n\n${notes.join("\n\n")}\n`;
}

// The extensions a blind session keeps: they connect models and the terminal, and add nothing
// to what the agent knows.
const BLIND_EXTENSIONS = ["llama-glimmer.ts", "nous-portal.ts", "pty-pager-guard.ts", "temenos.ts"];

function die(msg, code = 1) {
  console.error(`temenos: ${msg}`);
  process.exit(code);
}

function expandHome(p) {
  if (p === "~") return HOME;
  if (p.startsWith("~/")) return join(HOME, p.slice(2));
  return resolve(p);
}

function rpcHostCtl(payload) {
  return new Promise((res, rej) => {
    const conn = net.createConnection(join(RUN_DIR, "ctl.sock"));
    let data = "";
    conn.setEncoding("utf8");
    conn.on("error", rej);
    conn.on("connect", () => {
      conn.write(`${JSON.stringify(payload)}\n`);
    });
    conn.on("data", (chunk) => {
      data += chunk;
      const idx = data.indexOf("\n");
      if (idx !== -1) {
        conn.end();
        try {
          res(JSON.parse(data.slice(0, idx)));
        } catch (err) {
          rej(err);
        }
      }
    });
  });
}

// Sends a best-effort host desktop alert when a session hits a blocked private GitHub read.
const alertedTargets = new Map();
function notifyHostGithubBlocked(msg) {
  const key = `${msg.target || msg.path}`;
  const now = Date.now();
  if (now - (alertedTargets.get(key) ?? 0) < 30_000) return;
  alertedTargets.set(key, now);
  const title = "Temenos blocked GitHub read";
  const body = `Scoped token withheld for ${msg.target || msg.path}. Use /temenos github ro:all to allow.`;
  try {
    if (IS_DARWIN) {
      const esc = (s) => JSON.stringify(s);
      spawn("osascript", ["-e", `display notification ${esc(body)} with title ${esc(title)}`], {
        detached: true,
        stdio: "ignore",
      }).unref();
    } else {
      spawn("notify-send", ["-u", "normal", title, body], {
        detached: true,
        stdio: "ignore",
      }).unref();
    }
  } catch {
    // Desktop notification helper is best-effort.
  }
}

// Registers a session with the daemon for as long as this process holds the
// connection. `session.net` follows live changes, and a restarted daemon gets the
// session back with its current policy.
function leaseSession(session, onChange) {
  let conn;
  let released = false;

  const connect = () =>
    new Promise((res, rej) => {
      let buf = "";
      let attached = false;
      conn = net.createConnection(join(RUN_DIR, "ctl.sock"));
      conn.setEncoding("utf8");
      conn.on("connect", () => attach());
      conn.on("error", rej);
      conn.on("close", () => {
        rej(new Error("temenos-daemon closed the connection"));
        if (attached && !released) reconnect();
      });
      conn.on("data", (chunk) => {
        buf += chunk;
        for (let idx = buf.indexOf("\n"); idx !== -1; idx = buf.indexOf("\n")) {
          const msg = JSON.parse(buf.slice(0, idx));
          buf = buf.slice(idx + 1);
          if (msg.event === "net") {
            session.net = parseNetPolicy(msg.net);
            onChange();
          } else if (msg.event === "github") {
            session.github = parseGithubAccess(msg.github);
            onChange();
          } else if (msg.event === "chat") {
            session.chat = msg.id;
            onChange();
          } else if (msg.event === "github-blocked") {
            notifyHostGithubBlocked(msg);
          } else if (msg.ok) {
            attached = true;
            res();
          } else {
            rej(new Error(msg.error));
          }
        }
      });
    });
  const attach = () =>
    conn.write(
      `${JSON.stringify({
        op: "attach",
        ...session,
        net: formatNetPolicy(session.net),
        services: session.services.map(formatServiceSpec),
      })}\n`,
    );
  const reconnect = async () => {
    while (!released) {
      await sleep(500);
      try {
        await connect();
        return;
      } catch {
        // The daemon is still restarting.
      }
    }
  };

  return {
    connect,
    update: attach,
    release() {
      released = true;
      conn.destroy();
    },
  };
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function pidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

function readPid(file) {
  if (!existsSync(file)) return null;
  const n = Number(readFileSync(file, "utf8").trim());
  return Number.isInteger(n) ? n : null;
}

// A recorded pid can outlive its VM and be reused, so check what is running there. Callers
// clear away a VM that is gone, so not being able to tell, as in a sandbox that forbids
// `ps`, has to stop them.
function vmPid(runDir) {
  const pid = readPid(join(runDir, "vm.pid"));
  if (!(pid > 0)) return null;
  const { status, stdout, stderr, error } = spawnSync("ps", ["-o", "command=", "-p", String(pid)], { encoding: "utf8" });
  if (status === 0) return /vfkit|cloud-hypervisor/.test(stdout) ? pid : null;
  // For a process that does not exist, it fails without a word.
  if (status === 1 && !stdout && !stderr) return null;
  throw new Error(`cannot tell whether the microVM is running, so leaving it alone (${error?.message ?? stderr.trim()})`);
}

async function daemonAnswers() {
  try {
    return (await rpcHostCtl({ op: "ping" })).ok;
  } catch {
    return false;
  }
}

// Starts a host helper that outlives this command, for hosts where launchd or systemd
// has not started it already.
function spawnHelper(name, bin, args, env = {}) {
  const logFd = openSync(join(RUN_DIR, `${name}.log`), "a");
  const child = spawn(bin, args, {
    detached: true,
    stdio: ["ignore", logFd, logFd],
    env: { ...process.env, ...env },
  });
  child.unref();
  closeSync(logFd);
  return child.pid;
}

async function waitUntil(check, timeoutMs, stepMs = 100) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (await check()) return true;
    await sleep(stepMs);
  }
  return false;
}

async function ensureDaemon() {
  if (await daemonAnswers()) return;
  const pid = spawnHelper("daemon", DAEMON_BIN, [], { TEMENOS_RUN_DIR: RUN_DIR });
  writeFileSync(join(RUN_DIR, "daemon.pid"), `${pid}\n`);
  if (!(await waitUntil(daemonAnswers, 4000))) {
    die(`failed to start temenos-daemon (see ${join(RUN_DIR, "daemon.log")})`);
  }
}

async function isPortOpen(port) {
  return new Promise((res) => {
    const s = net.connect({ host: "127.0.0.1", port });
    s.once("connect", () => {
      s.destroy();
      res(true);
    });
    s.once("error", () => res(false));
  });
}

// The gateway holds the credentials (through the broker) and makes the provider calls,
// so the guest only ever names a model. temenos-daemon supervises both on demand.
async function ensureGateway() {
  try {
    const ready = await rpcHostCtl({ op: "ensure-gateway" });
    if (!ready.ok) throw new Error(ready.error || "failed to start host omp auth-gateway");
    const token = readFileSync(join(HOME, ".omp", "auth-gateway.token"), "utf8").trim();
    const res = await fetch(`http://127.0.0.1:${GATEWAY_PORT}/v1/models`, {
      headers: { authorization: `Bearer ${token}` },
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const { data } = await res.json();
    return [...new Set(data.map((model) => model.id.split("/")[0]))];
  } catch (err) {
    console.error(`temenos: warning: no models, the host omp auth-gateway is unavailable (${err.message})`);
    return [];
  }
}

function ensureSshKey() {
  mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
  mkdirSync(CONFIG_DIR, { recursive: true, mode: 0o700 });
  const privKey = join(STATE_DIR, "id_ed25519");
  const pubKey = `${privKey}.pub`;
  if (!existsSync(privKey) || !existsSync(pubKey)) {
    execFileSync(SSH_KEYGEN_BIN, ["-q", "-t", "ed25519", "-N", "", "-C", "temenos-host", "-f", privKey]);
    chmodSync(privKey, 0o600);
  }
  cpSync(pubKey, join(CONFIG_DIR, "authorized_keys"));
  return privKey;
}

// Follows Home Manager's chained Nix store symlinks to plain files, which is all the
// guest can read over virtiofs. (cpSync's `dereference` stops after one hop.)
function copyDereferenced(src, dest) {
  const real = realpathSync(src);
  const st = statSync(real);
  if (st.isDirectory()) {
    mkdirSync(dest, { recursive: true, mode: 0o755 });
    for (const entry of readdirSync(real)) {
      copyDereferenced(join(real, entry), join(dest, entry));
    }
    return;
  }
  if (st.isFile()) {
    copyFileSync(real, dest);
    chmodSync(dest, st.mode & 0o111 ? 0o755 : 0o644);
  }
}

// Everything one session reads from the host's agent setup, written fresh per launch so
// sessions never share or pull files out from under each other.
function writeSessionConfig(dir, { session, blind, providers, gatewayUrl }) {
  const { memory } = session;
  rmSync(dir, { recursive: true, force: true });
  const agentDir = join(dir, "agent");
  mkdirSync(agentDir, { recursive: true, mode: 0o700 });

  const hostAgentDir = join(HOME, ".omp", "agent");
  const personal = blind ? [] : ["rules", "commands", "skills", "managed-skills", "lessons-notice.txt"];
  for (const item of ["config.yml", "extensions", "themes", ...personal]) {
    const src = join(hostAgentDir, item);
    if (!existsSync(src)) continue;
    copyDereferenced(src, join(agentDir, item));
  }
  // Remove host-only macOS microphone/dictation extensions inside the Linux VM.
  // Local Glimmer extensions stay enabled and bridge over vsock via temenos-daemon.
  for (const hostOnly of ["dictation.ts", "parakeet.ts", "cache.mjs"]) {
    rmSync(join(agentDir, "extensions", hostOnly), { force: true });
  }

  if (blind) {
    const extensions = join(agentDir, "extensions");
    for (const name of existsSync(extensions) ? readdirSync(extensions) : []) {
      if (!BLIND_EXTENSIONS.includes(name)) rmSync(join(extensions, name), { recursive: true });
    }
  } else {
    if (AGENTS) copyDereferenced(AGENTS, join(agentDir, "AGENTS.md"));
    appendFileSync(join(agentDir, "AGENTS.md"), sandboxNote(session));
  }

  // An explicit empty mcp.json keeps the host's fnox secret broker out of the guest.
  writeFileSync(join(agentDir, "mcp.json"), JSON.stringify({ mcpServers: {} }));
  // JSON is valid YAML. The key is a placeholder: the host daemon adds the real token.
  writeFileSync(
    join(agentDir, "models.yml"),
    JSON.stringify({
      providers: Object.fromEntries(
        providers.map((id) => [
          id,
          {
            baseUrl: gatewayUrl,
            transport: "pi-native",
            apiKey: "temenos-session",
          },
        ]),
      ),
    }),
  );
  writeFileSync(
    join(dir, "overlay.yml"),
    JSON.stringify({
      computer: { enabled: false },
      stt: { enabled: false },
      startup: { checkUpdate: false },
      ...(memory === "off" ? { memories: { enabled: false } } : {}),
    }),
  );
}

// Shared secret between the host daemon and the guest's root-owned bridge, so only the
// real Nix daemon can use the Nix egress policy. Sessions never see it.
function ensureNixToken(configDir) {
  const path = join(configDir, "nix-token");
  if (!existsSync(path)) writeFileSync(path, randomBytes(16).toString("hex"), { mode: 0o600 });
  return readFileSync(path, "utf8").trim();
}

const isCurrent = (link, expected) => existsSync(link) && realpathSync(link) === expected;

// Builds the derivation the installed configuration evaluated to, from its .drv path. It
// is not evaluated again: a flake built with overridden inputs would otherwise produce a
// different output path than the one this CLI was installed with.
function ensureBuilt(link, expected, drv, what) {
  if (!isCurrent(link, expected)) {
    mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
    console.error(`temenos: building ${what} for this configuration (a minute or two)...`);
    const build = () =>
      spawnSync("nix", ["build", "--out-link", link, `${drv}^out`], {
        stdio: "inherit",
      }).status === 0;
    // A Linux builder that runs out of disk cleans up during the build, which can delete
    // what the build is reading. The second try has the space.
    if (!build() && !build()) {
      die(
        IS_DARWIN
          ? `could not build ${what}. After a first switch the Linux builder needs a moment; try again, or use omp-host`
          : `could not build ${what}; use omp-host meanwhile`,
      );
    }
  }
  return realpathSync(link);
}

function ensureGuestImage() {
  const image = ensureBuilt(GUEST_LINK, GUEST_IMAGE, GUEST_IMAGE_DRV, "the sandbox image");
  return { ...JSON.parse(readFileSync(join(image, "manifest.json"), "utf8")), image };
}

const ensureSessionParts = () => ({
  profile: ensureBuilt(PROFILE_LINK, GUEST_PROFILE, GUEST_PROFILE_DRV, "the sandbox's programs"),
  files: ensureBuilt(FILES_LINK, GUEST_FILES, GUEST_FILES_DRV, "the sandbox's dotfiles"),
});

// Incrementally mirrors host user/system fonts into STATE_DIR/fonts with symlinks
// dereferenced, so nix-darwin and Homebrew font symlinks work inside the Linux VM.
function syncHostFonts() {
  mkdirSync(FONTS_MIRROR_DIR, { recursive: true, mode: 0o755 });
  const wanted = new Set();
  const roots = [
    ["user", USER_FONTS],
    ...(IS_DARWIN ? [["system", SYSTEM_FONTS]] : []),
  ];
  for (let i = 0; i < roots.length; i++) {
    const [prefix, root] = roots[i];
    if (!existsSync(root)) continue;
    for (const entry of readdirSync(root, { recursive: true })) {
      const name = String(entry);
      const src = join(root, name);
      const st = statSync(src, { throwIfNoEntry: false });
      if (!st) continue;
      if (st.isDirectory() && lstatSync(src).isSymbolicLink()) {
        roots.push([join(prefix, name), realpathSync(src)]);
        continue;
      }
      if (!st.isFile() || !FONT_EXT_RE.test(name)) continue;
      const rel = join(prefix, name);
      wanted.add(rel);
      const dest = join(FONTS_MIRROR_DIR, rel);
      const cur = statSync(dest, { throwIfNoEntry: false });
      if (cur && cur.size === st.size && Math.floor(cur.mtimeMs) === Math.floor(st.mtimeMs)) continue;
      mkdirSync(dirname(dest), { recursive: true, mode: 0o755 });
      const tmp = `${dest}.tmp.${process.pid}`;
      try {
        copyFileSync(realpathSync(src), tmp);
        chmodSync(tmp, 0o644);
        utimesSync(tmp, st.atime, st.mtime);
        renameSync(tmp, dest);
      } catch {
        rmSync(tmp, { force: true });
      }
    }
  }
  for (const entry of readdirSync(FONTS_MIRROR_DIR, { recursive: true })) {
    const rel = String(entry);
    const full = join(FONTS_MIRROR_DIR, rel);
    if (lstatSync(full, { throwIfNoEntry: false })?.isFile() && !wanted.has(rel)) {
      rmSync(full, { force: true });
    }
  }
}

// Disk files are sparse: they take up only what the guest has written.
function ensureExt4Disk(path, label, sizeMb) {
  const size = sizeMb * 1024 * 1024;
  if (existsSync(path)) {
    // The guest grows the filesystem to match when it boots.
    if (statSync(path).size < size) truncateSync(path, size);
    return;
  }
  const fd = openSync(path, "w");
  closeSync(fd);
  truncateSync(path, size);
  execFileSync(MKFS_EXT4_BIN, ["-q", "-F", "-L", label, path], { stdio: "ignore" });
}

function sshProxyCommand(runDir) {
  if (IS_DARWIN) {
    return `${SOCAT_BIN} - UNIX-CONNECT:${join(runDir, "v.sock_ssh")}`;
  }
  return `${VSOCK_CONNECT_BIN} ${join(runDir, "v.sock")} 2222`;
}

// How ssh, and Nix through it, reaches the VM in `runDir`. Sessions do not share a
// connection: with a multiplexed one, a single terminal that stops reading stalls every
// other session.
function sshConfig(runDir, privKey) {
  const path = join(runDir, "ssh_config");
  const settings = [
    `IdentityFile ${privKey}`,
    "IdentitiesOnly yes",
    "StrictHostKeyChecking no",
    "UserKnownHostsFile /dev/null",
    "LogLevel ERROR",
    "ConnectTimeout 5",
    `ProxyCommand ${sshProxyCommand(runDir)}`,
  ];
  // Renamed into place, for the launches that read it at the same moment.
  const draft = `${path}.${process.pid}`;
  writeFileSync(draft, `${settings.join("\n")}\n`);
  renameSync(draft, path);
  return path;
}

function buildSshBaseArgs(runDir, privKey, { interactive = false } = {}) {
  return ["-F", sshConfig(runDir, privKey), interactive ? "-tt" : "-T", "agent@temenos"];
}

// Whether a command succeeds in a VM, outside of any session.
function guestRuns(runDir, privKey, command, timeout) {
  try {
    execFileSync(SSH_BIN, [...buildSshBaseArgs(runDir, privKey), ...command], { stdio: "ignore", timeout });
    return true;
  } catch {
    return false;
  }
}

// On Linux, the host /nix/store is mounted read-only at /nix/.ro-store inside the guest,
// so registering closure metadata via nix-store --load-db avoids copying gigabytes into nix-rw.img.
function registerRoStorePaths(runDir, privKey, storePath) {
  if (IS_DARWIN) return false;
  try {
    const closure = execFileSync("nix-store", ["-qR", storePath], { encoding: "utf8", maxBuffer: 16 * 1024 * 1024 })
      .trim()
      .split("\n")
      .filter(Boolean);
    if (closure.length === 0) return false;
    const dump = execFileSync("nix-store", ["--dump-db", ...closure], {
      encoding: "utf8",
      maxBuffer: 64 * 1024 * 1024,
    });
    const res = spawnSync(SSH_BIN, ["-F", sshConfig(runDir, privKey), "-T", "root@temenos", "register-ro-paths"], {
      input: dump,
      stdio: ["pipe", "ignore", "pipe"],
      timeout: 30000,
    });
    return res.status === 0;
  } catch {
    return false;
  }
}

// Makes a Nix store path available in a VM and GC-roots it under /cache/homes/<rootName>,
// preserving the previous root at <rootName>-prev so active/fallback sessions stay alive.
function deliverStorePath(runDir, privKey, storePath, rootName, label) {
  const rootPath = `/cache/homes/${rootName}`;
  const keep = ["nix-store", "-r", storePath, "--add-root", rootPath, "--option", "substitute", "false"];
  if (guestRuns(runDir, privKey, keep, 20000)) return false;

  // Keep the previous generation rooted until the next update so fallback launches stay valid.
  guestRuns(
    runDir,
    privKey,
    ["sh", "-c", `[ -L ${rootPath} ] && ln -sfn "$(readlink ${rootPath})" ${rootPath}-prev || true`],
    5000,
  );

  if (registerRoStorePaths(runDir, privKey, storePath) && guestRuns(runDir, privKey, keep, 20000)) {
    return true;
  }

  console.error(`temenos: copying ${label} into the sandbox (once per update)...`);
  const copied = spawnSync("nix", ["copy", "--quiet", "--no-check-sigs", "--to", "ssh-ng://root@temenos", storePath], {
    stdio: "inherit",
    env: { ...process.env, NIX_SSHOPTS: `-F ${sshConfig(runDir, privKey)}` },
  });
  if (copied.status !== 0 || !guestRuns(runDir, privKey, keep, 20000)) {
    die(`could not copy ${label} into the sandbox; if this repeats, run \`temenos stop\` and start again`);
  }
  return true;
}

function deliverSessionParts(runDir, privKey, parts) {
  const a = deliverStorePath(runDir, privKey, parts.profile, "profile", "programs");
  const b = deliverStorePath(runDir, privKey, parts.files, "files", "dotfiles");
  return a || b;
}

function spawnVirtiofsd(sockPath, sharedDir, extraArgs = []) {
  rmSync(sockPath, { force: true });
  const child = spawn(
    VIRTIOFSD_BIN,
    [
      "--socket-path",
      sockPath,
      "--shared-dir",
      sharedDir,
      "--sandbox",
      "none",
      "--cache",
      "auto",
      ...extraArgs,
    ],
    { detached: true, stdio: "ignore" },
  );
  child.unref();
  return child.pid;
}

async function waitForFile(path, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (existsSync(path)) return;
    await sleep(50);
  }
  throw new Error(`timed out waiting for ${path}`);
}

async function bootMicroVm({ manifest, runDir, portalDir, shares, nixDisk, cacheDisk, isolated }) {
  mkdirSync(runDir, { recursive: true, mode: 0o700 });
  mkdirSync(portalDir, { recursive: true, mode: 0o700 });

  const kernel = join(manifest.image, "kernel");
  const initrd = join(manifest.image, "initrd");
  const logPath = join(runDir, "vm.log");
  writeFileSync(join(runDir, "vm.json"), JSON.stringify({ image: manifest.image }));
  const vmmLogFd = openSync(join(runDir, "vmm.log"), "a");

  if (IS_DARWIN) {
    rmSync(join(runDir, "v.sock_ssh"), { force: true });
    rmSync(join(runDir, "vfkit.sock"), { force: true });

    const args = [
      "--cpus",
      String(VM_VCPU || manifest.vcpu || 4),
      "--memory",
      String(VM_MEM || manifest.mem || 4096),
      "--kernel",
      kernel,
      "--initrd",
      initrd,
      "--kernel-cmdline",
      manifest.cmdline,
      "--device",
      "virtio-rng",
      "--device",
      `virtio-serial,logFilePath=${logPath}`,
    ];

    if (manifest.storeOnDisk) {
      args.push("--device", `virtio-blk,path=${join(manifest.image, "store.disk")},readonly`);
    }
    args.push("--device", `virtio-blk,path=${nixDisk}`);
    args.push("--device", `virtio-blk,path=${cacheDisk}`);

    for (const share of shares) {
      args.push("--device", `virtio-fs,sharedDir=${share.dir},mountTag=${share.tag}`);
    }

    args.push(
      "--device",
      `virtio-vsock,port=2222,socketURL=${join(runDir, "v.sock_ssh")},connect`,
      "--device",
      `virtio-vsock,port=3128,socketURL=${join(runDir, "v.sock_3128")},listen`,
      "--device",
      `virtio-vsock,port=4000,socketURL=${join(runDir, "v.sock_4000")},listen`,
      "--device",
      `virtio-vsock,port=4001,socketURL=${join(runDir, "v.sock_4001")},listen`,
      "--device",
      `virtio-vsock,port=4002,socketURL=${join(runDir, "v.sock_4002")},listen`,
      "--restful-uri",
      `unix:///${join(runDir, "vfkit.sock")}`,
    );

    const child = spawn(VFKIT_BIN, args, {
      detached: !isolated,
      stdio: ["ignore", vmmLogFd, vmmLogFd],
    });
    if (!isolated) child.unref();
    writeFileSync(join(runDir, "vm.pid"), `${child.pid}\n`);
    return { pid: child.pid, helperPids: [] };
  }

  // Linux: cloud-hypervisor, with virtiofsd sharing the host's /nix/store read-only.
  const helperPids = [];
  const fsSpecs = [];
  const allShares = [{ tag: "ro-store", dir: "/nix/store", extra: [] }, ...shares];

  for (const share of allShares) {
    const fsSock = join(runDir, `fs-${share.tag}.sock`);
    const pid = spawnVirtiofsd(fsSock, share.dir, share.extra || []);
    helperPids.push(pid);
    await waitForFile(fsSock);
    fsSpecs.push(`tag=${share.tag},socket=${fsSock}`);
  }

  const vsockPath = join(runDir, "v.sock");
  const apiSock = join(runDir, "ch-api.sock");
  rmSync(vsockPath, { force: true });
  rmSync(apiSock, { force: true });

  const args = [
    "--cpus",
    `boot=${VM_VCPU || manifest.vcpu || 4}`,
    "--memory",
    `size=${VM_MEM || manifest.mem || 4096}M,shared=on`,
    "--kernel",
    kernel,
    "--initramfs",
    initrd,
    "--cmdline",
    manifest.cmdline,
    "--console",
    "null",
    "--serial",
    `file=${logPath}`,
    "--seccomp",
    "true",
    "--vsock",
    `cid=3,socket=${vsockPath}`,
    "--api-socket",
    apiSock,
    "--disk",
    `path=${nixDisk},image_type=raw`,
    `path=${cacheDisk},image_type=raw`,
    "--fs",
    ...fsSpecs,
  ];

  const child = spawn(CH_BIN, args, {
    detached: !isolated,
    stdio: ["ignore", vmmLogFd, vmmLogFd],
  });
  if (!isolated) child.unref();
  writeFileSync(join(runDir, "vm.pid"), `${child.pid}\n`);
  writeFileSync(join(runDir, "helpers.pids"), `${helperPids.join("\n")}\n`);
  return { pid: child.pid, helperPids };
}

async function startAndWaitVm({
  manifest,
  runDir,
  portalDir,
  shares,
  nixDisk,
  cacheDisk,
  isolated,
  privKey,
}) {
  console.error(
    isolated
      ? "temenos: starting isolated ephemeral microVM..."
      : "temenos: starting warm NixOS microVM...",
  );
  for (let attempt = 1; attempt <= 3; attempt++) {
    await bootMicroVm({ manifest, runDir, portalDir, shares, nixDisk, cacheDisk, isolated });
    if (await waitUntil(() => !vmPid(runDir) || guestRuns(runDir, privKey, ["true"], 2000), 30000, 200)) {
      if (vmPid(runDir)) return;
      // It exited. A VM that just stopped can hold its disks for a moment, so try again.
      await stopVmInDir(runDir);
      await sleep(1000);
    } else {
      break;
    }
  }
  await stopVmInDir(runDir);
  die(`the microVM did not come up (see ${join(runDir, "vm.log")} and vmm.log beside it)`);
}

async function withNamedLock(lockName, run) {
  mkdirSync(RUN_DIR, { recursive: true, mode: 0o700 });
  const lock = join(RUN_DIR, lockName);
  for (;;) {
    try {
      writeFileSync(lock, `${process.pid}\n`, { flag: "wx" });
      break;
    } catch (err) {
      if (err.code !== "EEXIST") throw err;
      const owner = readPid(lock);
      if (owner !== null && !pidAlive(owner)) rmSync(lock, { force: true });
      else await sleep(200);
    }
  }
  try {
    adoptOldLayout();
    return await run();
  } finally {
    rmSync(lock, { force: true });
  }
}

const withHostLock = (run) => withNamedLock("host.lock", run);
const withPrepareLock = (run) => withNamedLock("prepare.lock", run);

function warmShares() {
  return [
    { tag: "src", dir: SRC, guest: "/host/src" },
    { tag: "checkouts", dir: CHECKOUTS, guest: "/host/checkouts" },
    { tag: "wiki", dir: WIKI, guest: "/host/wiki" },
    { tag: "fonts", dir: USER_FONTS, guest: "/host/fonts" },
    { tag: "system-fonts", dir: SYSTEM_FONTS, guest: "/host/system-fonts" },
    { tag: "user-fonts", dir: FONTS_MIRROR_DIR, guest: "/host/user-fonts" },
    { tag: "ovnfs-git", dir: join(OVNFS_STATE, "git"), guest: "/host/ovnfs-git" },
    { tag: "ovnfs-bases", dir: join(OVNFS_STATE, "bases"), guest: "/host/ovnfs-bases" },
  ].filter((share) => existsSync(share.dir));
}

// What an isolated VM sees: the project, and the Git data that an ovnfs checkout keeps
// elsewhere.
function isolatedShares(repo) {
  const work = { tag: "work", dir: repo, guest: "/host/work" };
  const checkout = existsSync(join(repo, ".git")) && !lstatSync(join(repo, ".git")).isDirectory() && ovnfsCheckout(repo);
  if (!checkout) return [work];
  return [
    work,
    { tag: "ovnfs-git", dir: join(OVNFS_STATE, "git", checkout.name), guest: "/host/ovnfs-git" },
    { tag: "ovnfs-bases", dir: join(OVNFS_STATE, "bases", checkout.base), guest: "/host/ovnfs-bases" },
    { tag: "git-objects", dir: join(checkout.source, ".git", "objects"), guest: "/host/git-objects" },
  ].filter((share) => existsSync(share.dir));
}

// A warm VM's files and disks, in a directory named after its image.
const vmDirOf = (image) => join(VMS_DIR, basename(image).slice(0, 12));

// The last used one comes first: every launch marks the VM it joins.
function warmVmDirs() {
  if (!existsSync(VMS_DIR)) return [];
  const usedAt = (dir) => statSync(join(dir, "vm.json"), { throwIfNoEntry: false })?.mtimeMs ?? 0;
  return readdirSync(VMS_DIR)
    .map((name) => join(VMS_DIR, name))
    .sort((a, b) => usedAt(b) - usedAt(a));
}

// Before VMs had directories, the only one kept its files among the daemon's and its disks
// in `disks`. Moving them does not disturb it. This and the check for `adopted` in
// vmIsBusy can go once every host has switched past it.
function adoptOldLayout() {
  const oldDisks = join(STATE_DIR, "disks");
  if (!existsSync(oldDisks)) return;
  const record = join(RUN_DIR, "vm.json");
  const dir = vmDirOf(existsSync(record) ? JSON.parse(readFileSync(record, "utf8")).image : "old");
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const vmFiles = ["vm.json", "vm.pid", "vm.log", "vmm.log", "helpers.pids", "v.sock", "v.sock_ssh", "vfkit.sock"];
  for (const [from, names] of [
    [oldDisks, DISKS],
    [RUN_DIR, vmFiles],
  ]) {
    for (const name of names) if (existsSync(join(from, name))) renameSync(join(from, name), join(dir, name));
  }
  // Open sessions of the old CLI connect here again when they reload.
  for (const name of ["v.sock", "v.sock_ssh"]) {
    if (existsSync(join(dir, name))) symlinkSync(join(dir, name), join(RUN_DIR, name));
  }
  writeFileSync(join(dir, "adopted"), "");
  rmSync(oldDisks, { recursive: true });
}

// Each session keeps a file with its process id in its VM's directory. An agent can outlive
// that process for a while, but nobody is using it any more. Sessions of the old CLI left
// no file, so an adopted VM has to be asked.
function vmIsBusy(dir, privKey) {
  const markers = join(dir, "sessions");
  return (
    (existsSync(markers) && readdirSync(markers).some((id) => pidAlive(readPid(join(markers, id))))) ||
    (existsSync(join(dir, "adopted")) && guestRuns(dir, privKey, ["pgrep", "-x", "bwrap"], 10000))
  );
}

// Starts a new VM off with everything the last one downloaded and built. An idle one hands
// over its disks. One with open sessions keeps them, and the new VM gets a clone, which is
// Starts a new VM off with everything the last one downloaded and built. Always CoW-clones
// disks while a live previous VM stays running so interactive sessions can keep attaching
// to the previous warm VM without waiting for the new one to finish booting and copying.
async function inheritDisks(from, to, privKey) {
  const running = Boolean(vmPid(from));
  if (running) {
    if (vmIsBusy(from, privKey)) {
      console.error("temenos: the sandbox was updated; open sessions keep the old one until they end");
    }
    guestRuns(from, privKey, ["sync"], 30000);
  }
  for (const name of DISKS) {
    const disk = join(from, name);
    if (!existsSync(disk)) continue;
    if (running) clonePath(disk, join(to, name));
    else renameSync(disk, join(to, name));
  }
}

function linkDaemonSockets(runDir) {
  for (const sock of ["v.sock_3128", "v.sock_4000", "v.sock_4001", "v.sock_4002"]) {
    rmSync(join(runDir, sock), { force: true });
    symlinkSync(join(RUN_DIR, sock), join(runDir, sock));
  }
}

function readReady(dir) {
  const file = join(dir, "ready.json");
  if (!existsSync(file)) return null;
  try {
    const parsed = JSON.parse(readFileSync(file, "utf8"));
    if (parsed?.image && parsed?.profile && parsed?.files) return parsed;
  } catch {
    // Ignore corrupt or partial markers.
  }
  return null;
}

function writeReady(dir, info) {
  const file = join(dir, "ready.json");
  const tmp = `${file}.${process.pid}`;
  writeFileSync(tmp, `${JSON.stringify({ ...info, updatedAt: new Date().toISOString() })}\n`);
  renameSync(tmp, file);
}

function findReadyWarmVm() {
  for (const dir of warmVmDirs()) {
    if (!vmPid(dir)) continue;
    const ready = readReady(dir);
    if (ready) return { dir, ready };
  }
  return null;
}

const isDesiredBuilt = () =>
  isCurrent(GUEST_LINK, GUEST_IMAGE) &&
  isCurrent(PROFILE_LINK, GUEST_PROFILE) &&
  isCurrent(FILES_LINK, GUEST_FILES);

const desiredReadyMatch = (ready) =>
  Boolean(ready && ready.image === GUEST_IMAGE && ready.profile === GUEST_PROFILE && ready.files === GUEST_FILES);

function markWarmSession(runDir, sessionId) {
  const now = new Date();
  if (existsSync(join(runDir, "vm.json"))) utimesSync(join(runDir, "vm.json"), now, now);
  if (!sessionId) return;
  mkdirSync(join(runDir, "sessions"), { recursive: true, mode: 0o700 });
  writeFileSync(join(runDir, "sessions", sessionId), `${process.pid}\n`);
}

async function bootWarmVm(dir, privKey) {
  const manifest = ensureGuestImage();
  syncHostFonts();
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  await stopVmInDir(dir);
  const [nixDisk, cacheDisk] = DISKS.map((name) => join(dir, name));
  const last = warmVmDirs().find((other) => other !== dir);
  if (last && !existsSync(cacheDisk)) await inheritDisks(last, dir, privKey);
  ensureExt4Disk(nixDisk, "nix-rw", manifest.disks?.nixRwMb ?? DEFAULT_NIX_RW_MB);
  ensureExt4Disk(cacheDisk, "temenos-cache", manifest.disks?.cacheMb ?? DEFAULT_CACHE_MB);
  linkDaemonSockets(dir);
  for (const shared of [PORTAL_DIR, PRIVATE_SESSIONS_DIR, HOST_SESSIONS_DIR]) {
    mkdirSync(shared, { recursive: true, mode: 0o700 });
  }

  await startAndWaitVm({
    manifest,
    runDir: dir,
    portalDir: PORTAL_DIR,
    shares: [
      { tag: "config", dir: CONFIG_DIR },
      { tag: "portal", dir: PORTAL_DIR, extra: IS_DARWIN ? [] : ["--announce-submounts"] },
      { tag: "sessions", dir: PRIVATE_SESSIONS_DIR },
      { tag: "shared-sessions", dir: HOST_SESSIONS_DIR },
      ...warmShares(),
    ],
    nixDisk,
    cacheDisk,
    isolated: false,
    privKey,
  });
}

// Removes every warm VM but the last used one, unless it still has sessions.
async function retireOldVms(privKey) {
  for (const dir of warmVmDirs().slice(1)) {
    if (vmPid(dir) && vmIsBusy(dir, privKey)) continue;
    await stopVmInDir(dir);
    rmSync(dir, { recursive: true, force: true });
  }
}

// Leaves the VM of this CLI's image running with current programs/dotfiles delivered.
async function ensureWarmVm(privKey, parts = ensureSessionParts()) {
  const dir = vmDirOf(GUEST_IMAGE);
  syncHostFonts();
  if (!vmPid(dir)) await bootWarmVm(dir, privKey);
  deliverSessionParts(dir, privKey, parts);
  await withHostLock(async () => {
    const now = new Date();
    utimesSync(join(dir, "vm.json"), now, now);
    writeReady(dir, { image: GUEST_IMAGE, profile: parts.profile, files: parts.files });
    await retireOldVms(privKey);
  });
  return { dir, profile: parts.profile, files: parts.files };
}

// Everything sessions share on the host. Interactive warm launches never block on a
// background `prepare` build/copy when an earlier warm VM is already running and ready.
async function ensureHost(kind, sessionId, { allowFallback = true } = {}) {
  const { privKey, providers } = await withHostLock(async () => {
    const key = ensureSshKey();
    ensureNixToken(CONFIG_DIR);
    await ensureDaemon();
    const provs = await ensureGateway();
    return { privKey: key, providers: provs };
  });

  if (kind === "native") return { providers };
  if (kind === "isolated") return { manifest: ensureGuestImage(), privKey, providers };

  // Fast path: either the exact current VM/programs are already ready, or an earlier warm VM
  // is ready while an update prepares in the background.
  const fast = await withHostLock(async () => {
    const dir = vmDirOf(GUEST_IMAGE);
    const currentReady = vmPid(dir) ? readReady(dir) : null;
    if (isDesiredBuilt() && desiredReadyMatch(currentReady)) {
      syncHostFonts();
      markWarmSession(dir, sessionId);
      return { runDir: dir, profile: currentReady.profile, files: currentReady.files, fallback: false };
    }
    if (allowFallback) {
      const ready = findReadyWarmVm();
      if (ready) {
        syncHostFonts();
        markWarmSession(ready.dir, sessionId);
        return {
          runDir: ready.dir,
          profile: ready.ready.profile,
          files: ready.ready.files,
          fallback: true,
        };
      }
    }
    return null;
  });

  if (fast) {
    if (fast.fallback) {
      rpcHostCtl({ op: "prepare", ifIdle: true }).catch(() => {});
      console.error("temenos: using warm sandbox while update prepares in background");
    }
    return { ...fast, privKey, providers };
  }

  // Cold path: no running warm VM yet; build, boot, and seed under prepare.lock.
  return withPrepareLock(async () => {
    const warm = await ensureWarmVm(privKey);
    await withHostLock(() => markWarmSession(warm.dir, sessionId));
    return { runDir: warm.dir, profile: warm.profile, files: warm.files, fallback: false, privKey, providers };
  });
}

// Lets go of a session's VM. If a newer one has taken over, a process that outlives this
// one stops it, because stopping takes a while and the terminal may be closing.
function leaveWarmVm(runDir, sessionId) {
  rmSync(join(runDir, "sessions", sessionId), { force: true });
  if (warmVmDirs()[0] === runDir) return;
  spawnHelper("retire", process.execPath, [...process.execArgv, process.argv[1], "retire"]);
}

// Runs in the background on login (when keepWarm is true) and after a switch, so the next
// launch finds the image built and the warm VM already booted and seeded.
async function prepareImage() {
  await withPrepareLock(async () => {
    ensureGuestImage();
    const parts = ensureSessionParts();
    const privKey = await withHostLock(() => {
      const key = ensureSshKey();
      ensureNixToken(CONFIG_DIR);
      return key;
    });
    if (KEEP_WARM || warmVmDirs().some((dir) => vmPid(dir))) {
      await ensureWarmVm(privKey, parts);
    }
  });
}

function stopPidFile(file) {
  const pid = readPid(file);
  if (pid && pidAlive(pid)) {
    try {
      process.kill(pid, "SIGTERM");
    } catch {
      // Ignore already-exited process.
    }
  }
  rmSync(file, { force: true });
}

async function stopVmInDir(runDir) {
  const pid = vmPid(runDir);
  if (pid) {
    process.kill(pid, "SIGTERM");
    if (!(await waitUntil(() => !pidAlive(pid), 5000))) process.kill(pid, "SIGKILL");
  }
  rmSync(join(runDir, "vm.pid"), { force: true });

  const helperFile = join(runDir, "helpers.pids");
  if (!existsSync(helperFile)) return;
  for (const line of readFileSync(helperFile, "utf8").split("\n")) {
    const pid = Number(line.trim());
    if (pidAlive(pid)) process.kill(pid, "SIGTERM");
  }
  rmSync(helperFile, { force: true });
}

// A project's .temenos.toml sits where the agent can write, so each version of it needs
// one approval on the host before it can shape a session.
function readProjectConfig(repo) {
  const path = join(repo, ".temenos.toml");
  if (!existsSync(path)) return {};
  const text = readFileSync(path, "utf8");
  const overrides = parseProjectConfig(text);

  const approvals = join(STATE_DIR, "approved-configs");
  const digest = createHash("sha256").update(`${path}\0${text}`).digest("hex");
  const approved = existsSync(approvals) ? readFileSync(approvals, "utf8").split("\n") : [];
  if (!approved.includes(digest)) {
    console.error(`temenos: ${path} is new or changed:\n\n${text.trimEnd().replace(/^/gm, "    ")}\n`);
    if (!askHostYesNo("temenos: use these settings for this project? [y/N]")) {
      die(`not starting with unapproved settings; edit or remove ${path}`);
    }
    mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
    writeFileSync(approvals, `${[...approved.filter(Boolean), digest].join("\n")}\n`, { mode: 0o600 });
  }
  return overrides;
}

function loadMergedPolicy(repo, cliOpts) {
  const globalCfg = join(HOME, ".config", "temenos", "config.toml");
  const globalOverrides = existsSync(globalCfg) ? parseProjectConfig(readFileSync(globalCfg, "utf8")) : {};
  const base = mergePolicy(DEFAULT_CONFIG, globalOverrides, {});
  return mergePolicy(base, repo ? readProjectConfig(repo) : {}, cliOpts);
}

// The enclosing git repository (or the wiki vault itself), as long as sharing it
// exposes no more than sharing `cwd`.
function findRepo(cwd, place) {
  if (existsSync(WIKI) && isWithin(cwd, WIKI)) return WIKI;
  for (let dir = cwd; dirname(dir) !== dir; dir = dirname(dir)) {
    if (classify(dir).kind !== place.kind) break;
    if (existsSync(join(dir, ".git"))) return dir;
  }
  return cwd;
}

function classify(dir) {
  return classifyCwd(dir, { home: HOME, roots: [SRC, CHECKOUTS, WIKI].filter(existsSync), denied: DENIED });
}

// Git on the host runs programs named in a repository's config and hooks, so the guest
// may read those but not change them. Binding .git itself stops it being swapped out.
function gitMounts(repo) {
  const dotGit = join(repo, ".git");
  if (!existsSync(dotGit)) return [];
  if (lstatSync(dotGit).isDirectory()) return gitDirMounts(dotGit, repo);

  // An ovnfs checkout keeps its git data elsewhere. Ask ovnfs where, never the pointers
  // on disk: the agent can edit those to name another project.
  const mounts = [{ path: dotGit, mode: "ro" }];
  const checkout = ovnfsCheckout(repo);
  if (checkout) {
    const gitDir = join(OVNFS_STATE, "git", checkout.name);
    const objects = join(OVNFS_STATE, "bases", checkout.base, "objects");
    mounts.push(
      ...gitDirMounts(gitDir, repo),
      { path: objects, mode: "rw" },
      { path: join(objects, "info"), mode: "ro" },
      { path: join(checkout.source, ".git", "objects"), mode: "ro" },
    );
  }
  return mounts;
}

// The same for the repositories inside a project. Those a session makes itself, or puts in
// the place of one of these, are not covered: mounts are settled when it starts.
function nestedGitMounts(project) {
  const { dirs, links } = findNestedGit(project);
  return [...dirs.flatMap((dir) => gitDirMounts(dir, project)), ...links.map((path) => ({ path, mode: "ro" }))];
}

// Likewise direnv, which loads what it kept in .direnv without asking again.
function guardDirenv(repo) {
  const dir = join(repo, ".direnv");
  if (!existsSync(join(repo, ".envrc")) || lstatSync(dir, { throwIfNoEntry: false })?.isSymbolicLink()) return [];
  mkdirSync(dir, { recursive: true });
  return [{ path: dir, mode: "ro" }];
}

// `root` is the folder shared for writing that these are the repositories of.
function gitDirMounts(gitDir, root) {
  const hooks = join(gitDir, "hooks");
  if (!existsSync(hooks)) mkdirSync(hooks);
  const configs = [join(gitDir, "config"), join(gitDir, "config.worktree")];
  const guards = [...configs, hooks, ...includeGuards(configs, [gitDir, root])]
    .filter((path) => existsSync(path) && !lstatSync(path).isSymbolicLink())
    .map((path) => ({ path, mode: "ro" }));
  const submodules = submoduleGitDirs(gitDir).flatMap((dir) => gitDirMounts(dir, root));
  return [{ path: gitDir, mode: "rw" }, ...guards, ...submodules];
}

// The files that configs include are settings as well, and a missing one would be the
// session's to supply. Only those right inside a folder in `bound` can be held in place:
// any folder further down can be moved aside for one the session made.
function includeGuards(configs, bound) {
  return [...new Set(configs.flatMap(includedConfigs))].filter((path) => {
    const held = bound.includes(dirname(path)) && !lstatSync(path, { throwIfNoEntry: false })?.isSymbolicLink();
    if (held && !existsSync(path)) writeFileSync(path, "");
    if (!held && bound.some((dir) => isWithin(path, dir))) {
      console.error(`temenos: ${path} holds settings for git, and this session can change it`);
    }
    return held;
  });
}

function ovnfsCheckout(repo) {
  try {
    const out = execFileSync("ovnfs", ["ls", basename(repo), "--json"], { encoding: "utf8", stdio: "pipe" });
    return JSON.parse(out).checkouts.find((c) => c.path === repo && c.git);
  } catch {
    return undefined; // Not a checkout, or no ovnfs on this host.
  }
}

function resolveBringIn(rawPath) {
  const path = expandHome(rawPath);
  if (!existsSync(path)) throw new Error(`path does not exist: ${path}`);
  const real = realpathSync(path);
  // Both names count: home-manager links files like ~/.ssh/config into the Nix store.
  const exposes = deniedOverlap(path, DENIED) ?? deniedOverlap(real, DENIED);
  if (exposes) throw new Error(`${rawPath} would expose ${exposes}, which never enters the sandbox`);
  return real;
}

function clonePath(src, dest) {
  if (!IS_DARWIN) {
    execFileSync("cp", ["--reflink=auto", "-a", src, dest], { stdio: "pipe" });
    return;
  }
  try {
    execFileSync("/bin/cp", ["-c", "-R", src, dest], { stdio: "ignore" });
  } catch {
    // clonefile(2) cannot cross volumes.
    execFileSync("/bin/cp", ["-R", "-p", src, dest], { stdio: "pipe" });
  }
}

// Copies a host path into a session's /in. The copy is finished out of the guest's reach
// and then renamed into place, so the guest cannot redirect the write. A name already
// taken gets a number: the agent may still be using the earlier file.
function stageIntoPortal(portalDir, sessionId, path) {
  const dir = join(portalDir, sessionId, "in");
  const { name: stem, ext } = parse(path);
  let name = basename(path);
  for (let n = 2; lstatSync(join(dir, name), { throwIfNoEntry: false }); n++) name = `${stem}-${n}${ext}`;
  const staging = join(STATE_DIR, "staging", randomBytes(6).toString("hex"));
  mkdirSync(staging, { recursive: true, mode: 0o700 });
  try {
    clonePath(path, join(staging, name));
    renameSync(join(staging, name), join(dir, name));
  } finally {
    rmSync(staging, { recursive: true, force: true });
  }
  return name;
}

// Brought-in copies stay for a week in case the agent left something useful in /in.
// Session configs are normally removed on exit; this catches killed launches.
function sweepStale(liveIds) {
  const day = 24 * 60 * 60 * 1000;
  for (const [root, keepMs] of [
    [PORTAL_DIR, 7 * day],
    [join(CONFIG_DIR, "sessions"), day],
    [join(STATE_DIR, "iso"), day],
    [NATIVE_DIR, day],
    [NATIVE_PROFILES_DIR, day],
  ]) {
    if (!existsSync(root)) continue;
    for (const id of readdirSync(root)) {
      const stat = statSync(join(root, id), { throwIfNoEntry: false });
      if (!stat || liveIds.includes(id) || Date.now() - stat.mtimeMs < keepMs) continue;
      rmSync(join(root, id), { recursive: true, force: true });
    }
  }
}

function openCheckout(source, name) {
  const out = execFileSync("ovnfs", ["new", "--name", name, source], { encoding: "utf8" });
  return out.trim().split("\n").pop();
}

const askHostYesNo = (question) => /^[yY]$/.test(askHost(question));

function askHost(question) {
  try {
    return execFileSync(
      "sh",
      [
        "-c",
        `printf '%s ' "$1" > /dev/tty; IFS= read -r ans < /dev/tty; printf '%s' "$ans"`,
        "--",
        question,
      ],
      { encoding: "utf8" },
    ).trim();
  } catch {
    return "";
  }
}

// A --darwin session has no VM. nono confines it on macOS itself, to the same mount plan, and
// everything else goes through the same daemon as for the others.
function nativeLaunch({ session, command, mounts, dirs, relays, ompArgs, cwd, repo }) {
  const base = JSON.parse(readFileSync(NONO_PROFILE, "utf8"));
  const writable = mounts.filter((m) => m.mode === "rw").map((m) => m.dest);
  const readable = mounts.filter((m) => m.mode === "ro").map((m) => m.dest);
  const quoted = (path) => JSON.stringify(path);
  const caches = {
    XDG_CACHE_HOME: join(dirs.cache, session.memory === "off" ? "xdg-private" : "xdg"),
    BUN_INSTALL_CACHE_DIR: join(dirs.cache, "bun"),
    CARGO_HOME: join(dirs.cache, "cargo"),
    NPM_CONFIG_CACHE: join(dirs.cache, "npm"),
    UV_CACHE_DIR: join(dirs.cache, "uv"),
    UV_PYTHON_INSTALL_DIR: join(dirs.cache, "uv", "python"),
    TEMENOS_DIRENV_DIR: join(dirs.cache, "direnv"),
  };
  for (const dir of Object.values(caches)) mkdirSync(dir, { recursive: true, mode: 0o700 });

  const proxy = `http://127.0.0.1:${relays.proxyPort}`;
  // Git takes GitHub's plain address to the proxy, which encrypts and signs in; see github.mjs.
  const git = [
    ...["https://github.com/", "git@github.com:", "ssh://git@github.com/"].map((url) => ["url.http://github.com/.insteadOf", url]),
    ["http.http://github.com/.proxy", proxy],
  ];
  const direnvDir = join(dirs.root, "direnv");
  const hostDirenv = join(HOME, ".config", "direnv");
  mkdirSync(direnvDir, { recursive: true, mode: 0o700 });
  if (existsSync(hostDirenv)) copyDereferenced(hostDirenv, direnvDir);
  appendFileSync(join(direnvDir, "direnvrc"), readFileSync(join(import.meta.dirname, "direnv-layout.sh"), "utf8"));
  writeFileSync(join(direnvDir, "direnv.toml"), `[whitelist]\nprefix = [${quoted(repo)}]\n`);
  const ghDir = join(dirs.root, "gh");
  mkdirSync(ghDir, { recursive: true, mode: 0o700 });
  writeFileSync(
    join(ghDir, "config.yml"),
    `version: "1"\ngit_protocol: https\nhttp_unix_socket: ${join(dirs.sockets, "proxy.sock")}\n`,
  );

  const profile = {
    ...base,
    filesystem: {
      ...base.filesystem,
      allow: [...writable, dirs.root, dirs.portal, dirs.cache, dirs.transcripts],
      read: [...base.filesystem.read, ...readable],
      unix_socket_dir: [dirs.sockets],
    },
    network:
      session.net.kind === "open" ? { block: false } : { block: true, open_port: [relays.gatewayPort, relays.proxyPort] },
    // Read-only places inside writable ones, and writable ones that must stay where they are,
    // or a changed copy could take their place.
    unsafe_macos_seatbelt_rules: [
      ...readable
        .filter((path) => writable.some((dir) => isWithin(path, dir)))
        .map((path) => `(deny file-write* (subpath ${quoted(path)}))`),
      ...writable
        .filter((path) => writable.some((dir) => dir !== path && isWithin(path, dir)))
        .map((path) => `(deny file-write* (literal ${quoted(path)}))`),
    ],
    environment: {
      allow_vars: ["*"],
      deny_vars: ["*TOKEN*", "*SECRET*", "*PASSWORD*", "*CREDENTIAL*", "*API_KEY*", "SSH_AUTH_SOCK", "OP_*", "OMP*", "PI_*", "BUN_OPTIONS", "NODE_OPTIONS"],
      case_insensitive_vars: true,
      set_vars: {
        ...caches,
        PI_CONFIG_DIR: relative(HOME, dirs.root),
        ...(session.memory === "off" ? { MEMO_DISABLE: "1" } : { MEMORY_DIR: WIKI }),
        DIRENV_CONFIG: direnvDir,
        // Nix's crash reporter cannot start here, and says so at every command.
        DETSYS_IDS_TELEMETRY: "disabled",
        GH_CONFIG_DIR: ghDir,
        GH_TOKEN: "temenos-session",
        GIT_CONFIG_COUNT: String(git.length),
        ...Object.fromEntries(git.flatMap(([key, value], i) => [[`GIT_CONFIG_KEY_${i}`, key], [`GIT_CONFIG_VALUE_${i}`, value]])),
        ...(session.net.kind === "open"
          ? {}
          : Object.fromEntries(["http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"].map((name) => [name, proxy]))),
        TEMENOS_SESSION_ID: session.id,
        TEMENOS_MEMORY: session.memory,
        TEMENOS_NET: formatNetPolicy(session.net),
        TEMENOS_GITHUB: session.github,
        TEMENOS_SCOPE: session.scope,
        TEMENOS_GATEWAY_URL: relays.gatewayUrl,
        TEMENOS_CTL_SOCK: join(dirs.sockets, "ctrl.sock"),
        BULLA_HUB_SOCKET: join(dirs.sockets, "bulla.sock"),
        TEMENOS_PORTS_SOCK: join(dirs.sockets, "ports.sock"),
        TEMENOS_RELOAD_FILE: join(dirs.portal, "ctl", "reload.json"),
      },
    },
  };
  const profilePath = join(dirs.profiles, `${session.id}.json`);
  mkdirSync(dirs.profiles, { recursive: true, mode: 0o700 });
  writeFileSync(profilePath, JSON.stringify(profile), { mode: 0o600 });
  const overlay = isOmpSubcommand(ompArgs) ? [] : ["--config", join(dirs.root, "overlay.yml")];
  const program = command === "shell" ? ["/bin/zsh", "-f", ...ompArgs] : [OMP_BIN, ...overlay, ...ompArgs];
  return [NONO_BIN, "-s", "run", "--profile", profilePath, "--workdir", cwd, "--", ...program];
}

// Deletes what sessions on macOS downloaded for projects that are gone.
function pruneNativeCaches() {
  if (!existsSync(NATIVE_CACHES_DIR)) return;
  for (const name of readdirSync(NATIVE_CACHES_DIR)) {
    if (!existsSync(decodeURIComponent(name))) rmSync(join(NATIVE_CACHES_DIR, name), { recursive: true, force: true });
  }
}

// Transcripts of a project's memory-off sessions, or of one blind run: an agent that found
// those of earlier runs would not be blind.
const privateSessions = (bucket, blindRun) =>
  blindRun ? join(PRIVATE_SESSIONS_DIR, "blind", blindRun) : join(PRIVATE_SESSIONS_DIR, bucket);

// Where a session's transcripts live. Memory-on sessions use the project's normal omp
// history, so the host sees them too; the others get a tree of their own.
function transcriptPlan(bucket, memory, isolated, blindRun) {
  const ompSessions = join(HOME, ".omp", "agent", "sessions");
  if (memory !== "off") {
    return {
      host: join(HOST_SESSIONS_DIR, bucket),
      mount: { src: `/host/shared-sessions/${bucket}`, dest: join(ompSessions, bucket), mode: "rw" },
    };
  }
  return {
    host: join(privateSessions(bucket, blindRun), bucket),
    mount: { src: isolated ? "/host/sessions" : `/host/sessions/${bucket}`, dest: ompSessions, mode: "rw" },
  };
}

function carryTranscript(id, from, to) {
  mkdirSync(to, { recursive: true, mode: 0o700 });
  for (const name of readdirSync(from)) {
    if (name.endsWith(`_${id}.jsonl`) || name.endsWith(`_${id}`)) {
      cpSync(join(from, name), join(to, name), { recursive: true });
    }
  }
}

// The guest's request to restart with another policy, or null. The guest writes this file.
function takeReloadRequest(path) {
  const stat = lstatSync(path, { throwIfNoEntry: false });
  if (!stat?.isFile() || stat.size > 4096) return null;
  const text = readFileSync(path, "utf8");
  rmSync(path, { force: true });
  return parseReload(text);
}

// The real folder a running session asked to change, or null after saying why it can't.
function requestedFolder(path) {
  try {
    const dir = resolveBringIn(path);
    if (!statSync(dir).isDirectory()) throw new Error(`not a folder: ${path}`);
    const problem = addDirProblem(dir, [SRC, CHECKOUTS]);
    if (problem) throw new Error(problem);
    return dir;
  } catch (err) {
    // omp is about to take over the screen again.
    askHostYesNo(`temenos: ${err.message}. Press Enter to go back.`);
    return null;
  }
}

const seedPath = ({ profile, files }) =>
  join(SEEDS_DIR, `${basename(GUEST_IMAGE).slice(0, 12)}-${basename(profile).slice(0, 12)}-${basename(files).slice(0, 12)}.img`);

async function startIsolatedVm({ manifest, sessionId, repo, transcripts, privKey, parts }) {
  const root = join(STATE_DIR, "iso", sessionId);
  const [runDir, configDir, portalDir] = ["r", "config", "portal"].map((name) => join(root, name));
  for (const dir of [runDir, configDir, portalDir]) mkdirSync(dir, { recursive: true, mode: 0o700 });
  const cleanup = async () => {
    await stopVmInDir(runDir);
    rmSync(root, { recursive: true, force: true });
  };
  copyFileSync(`${privKey}.pub`, join(configDir, "authorized_keys"));
  ensureNixToken(configDir);
  // One daemon serves every VM, so `temenos net`, `in`, and `status` see this session too.
  linkDaemonSockets(runDir);
  mkdirSync(transcripts, { recursive: true, mode: 0o700 });

  const nixDisk = join(root, "nix-rw.img");
  const cacheDisk = join(root, "cache.img");
  const seed = seedPath(parts);
  if (existsSync(seed)) clonePath(seed, nixDisk);
  else ensureExt4Disk(nixDisk, "nix-rw", manifest.disks?.nixRwMb ?? DEFAULT_NIX_RW_MB);
  ensureExt4Disk(cacheDisk, "temenos-cache", 8192);
  await startAndWaitVm({
    manifest,
    runDir,
    portalDir,
    shares: [
      { tag: "config", dir: configDir },
      { tag: "portal", dir: portalDir },
      { tag: "sessions", dir: transcripts },
      ...isolatedShares(repo),
    ],
    nixDisk,
    cacheDisk,
    isolated: true,
    privKey,
  });
  if (deliverSessionParts(runDir, privKey, parts)) {
    // Nothing else has run here yet, so the next isolated VM can start from this disk.
    guestRuns(runDir, privKey, ["sync"], 30000);
    mkdirSync(SEEDS_DIR, { recursive: true, mode: 0o700 });
    const current = [seed];
    for (const path of readdirSync(SEEDS_DIR).map((name) => join(SEEDS_DIR, name))) {
      if (!current.includes(path)) rmSync(path);
    }
    clonePath(nixDisk, `${seed}.new`);
    renameSync(`${seed}.new`, seed);
  }
  return { runDir, configDir, portalDir, cleanup };
}

// Extracts GitHub `owner/repo` slugs from git remotes on the host so `github=ro` tokens
// stay scoped strictly to repositories mounted in this session.
function detectGithubRepos(dirs) {
  const repos = new Set();
  for (const dir of dirs) {
    if (!dir || !existsSync(join(dir, ".git"))) continue;
    try {
      const out = execFileSync("git", ["-C", dir, "config", "--get-regexp", "^remote\\..*\\.url$"], {
        encoding: "utf8",
        stdio: ["ignore", "pipe", "ignore"],
      });
      for (const line of out.split("\n")) {
        const idx = line.indexOf(" ");
        if (idx === -1) continue;
        const slug = parseGithubRepoUrl(line.slice(idx + 1).trim());
        if (slug) repos.add(slug);
      }
    } catch {
      // No remotes configured or not a readable git dir.
    }
  }
  return [...repos];
}

// Arguments like `@notes.md` name host files.
function shareFileArgs(ompArgs, share) {
  return ompArgs.map((arg) => {
    const path = arg.startsWith("@") ? expandHome(arg.slice(1)) : "";
    return path && existsSync(path) ? `@${share(path)}` : arg;
  });
}

// Copied text that happens to be a path is only text; a dropped or copied file is meant
// to be shared. Terminals send both alike, but only the text matches the clipboard. Linux
// has no single clipboard to ask, so there a pasted path always counts as a file.
function isClipboardText(text) {
  if (!IS_DARWIN) return false;
  try {
    const env = { ...process.env, LC_ALL: "en_US.UTF-8" };
    return execFileSync("/usr/bin/pbpaste", { encoding: "utf8", env, stdio: "pipe" }).trim() === text.trim();
  } catch {
    return false;
  }
}

function sharePastedFiles(share) {
  return (text, { files }) => {
    const paths = pastedPaths(text, existsSync);
    if (!paths || (!files && isClipboardText(text))) return null;
    const shared = paths.map((path) => {
      try {
        return escapePath(share(path));
      } catch (err) {
        return `[not shared: ${err.stderr?.toString().trim() || err.message}]`;
      }
    });
    return `${shared.join(" ")}${/\s$/.test(text) ? " " : ""}`;
  };
}

// Runs a command on its own pty, passing this terminal through `filter` on the way in and
// `output` on the way out.
async function relayTerminal(command, filter, output, onSpawn) {
  const { stdin, stdout } = process;
  const stty = (...args) => execFileSync("stty", args, { encoding: "utf8", stdio: ["inherit", "pipe", "inherit"] }).trim();
  const size = () => [stdout.columns || 80, stdout.rows || 24];
  const [cols, rows] = size();
  const cooked = stty("-g");
  // Not setRawMode: that leaves output processing on, which breaks full-screen programs.
  stty("raw", "-echo");
  let undecided;
  let resize;
  let onInput;
  try {
    const child = Bun.spawn(command, {
      env: process.env,
      terminal: { cols, rows, name: process.env.TERM, data: (_, chunk) => output.pass(chunk) },
    });
    onSpawn(child);
    resize = () => child.terminal.resize(...size());
    onInput = (chunk) => {
      clearTimeout(undecided);
      child.terminal.write(filter.push(chunk));
      if (filter.undecided) undecided = setTimeout(() => child.terminal.write(filter.flush()), 10);
    };
    stdout.on("resize", resize);
    stdin.on("data", onInput);
    stdin.resume();
    return await child.exited;
  } finally {
    clearTimeout(undecided);
    if (resize) stdout.off("resize", resize);
    if (onInput) stdin.off("data", onInput);
    stdin.pause();
    await new Promise((done) => stdout.write("", done));
    stty(cooked);
  }
}

async function runSession(opts, command = "omp") {
  const hostOnly = hostOnlyOption(opts.ompArgs);
  if (hostOnly) die(`${hostOnly} works on files outside the sandbox; run it with omp-host`);
  if (opts.cwd) process.chdir(expandHome(opts.cwd));
  let cwd = realpathSync(process.cwd());
  let place = classify(cwd);
  if (place.kind === "refused") {
    die(`starting in ${cwd} would expose ${place.exposes}; cd into a project first, or use omp-host`);
  }
  let repo = place.kind === "scratch" ? null : findRepo(cwd, place);
  if (opts.blind && (opts.darwin || (opts.memory ?? "off") !== "off")) {
    die("a --blind session has its own VM and no memory; leave out --darwin and --memory");
  }
  const policy = opts.blind ? blindPolicy(opts) : loadMergedPolicy(repo, opts);
  const native = policy.darwin;
  if (native && !IS_DARWIN) die("--darwin is for macOS");
  const addFlags = opts.add.map((add) => ({ path: expandHome(add.path), mode: add.mode }));

  if (!repo && (policy.cow || policy.isolated || policy.darwin)) {
    die("--cow, --isolated, --blind, and --darwin need a project directory; cd into one first");
  }
  if (policy.cow) {
    const tag = `temenos-${basename(repo)}-${randomBytes(3).toString("hex")}`;
    const checkout = realpathSync(openCheckout(repo, tag));
    cwd = join(checkout, relative(repo, cwd));
    repo = checkout;
    place = classify(cwd);
    console.error(`temenos: working in ovnfs checkout ${tag}; bring it back with \`ovnfs land ${tag}\``);
  }
  if (!repo) {
    console.error("temenos: your home directory is not shared; this session starts in an empty one");
  }

  const isolated = !native && (policy.isolated || place.kind === "isolated");
  const adds = policy.add.map((add) => ({ path: resolveBringIn(add.path), mode: add.mode }));
  const mounted = isolated ? [] : adds.filter((a) => native || [SRC, CHECKOUTS].some((root) => isWithin(a.path, root)));
  const staged = adds.filter((a) => !mounted.includes(a));
  const unwritable = staged.find((a) => a.mode === "rw");
  if (unwritable) {
    die(`${unwritable.path} can only be copied in, not shared writable; use :ro, or start from ~/src`);
  }

  const sessionId = randomBytes(6).toString("hex");
  const blindRun = policy.blind === true ? sessionId : policy.blind;
  const kind = native ? "native" : isolated ? "isolated" : "warm";
  const hostState = await ensureHost(kind, sessionId);
  const { runDir, manifest, privKey, providers } = hostState;
  const bucket = sessionBucket(cwd, HOME);
  const isolatedParts = isolated ? ensureSessionParts() : null;
  const sessionProfile = isolated ? isolatedParts.profile : hostState.profile;
  const sessionFilesRoot = isolated ? isolatedParts.files : hostState.files;
  const sessionFiles = sessionFilesRoot ? join(sessionFilesRoot, blindRun ? "blind" : "normal") : undefined;

  let vm = {
    runDir,
    configDir: CONFIG_DIR,
    portalDir: PORTAL_DIR,
    cleanup: () => leaveWarmVm(runDir, sessionId),
  };
  if (native) {
    vm.cleanup = () => {
      rmSync(join(NATIVE_DIR, sessionId), { recursive: true, force: true });
      rmSync(join(NATIVE_PROFILES_DIR, `${sessionId}.json`), { force: true });
    };
    pruneNativeCaches();
  }
  if (isolated) {
    const transcripts = privateSessions(bucket, blindRun);
    vm = await startIsolatedVm({ manifest, sessionId, repo, transcripts, privKey, parts: isolatedParts });
  } else {
    sweepStale((await rpcHostCtl({ op: "list" })).sessions.map((s) => s.id));
  }

  const portal = join(vm.portalDir, sessionId);
  for (const dir of ["in", "ctl"]) mkdirSync(join(portal, dir), { recursive: true, mode: 0o700 });
  const stage = (path) => join(native ? join(portal, "in") : "/in", stageIntoPortal(vm.portalDir, sessionId, path));
  for (const add of staged) stage(add.path);

  const shares = native
    ? [{ host: "/", guest: "/" }]
    : (isolated ? isolatedShares(repo) : warmShares()).map((share) => ({ host: share.dir, guest: share.guest }));
  const writable = [repo, ...mounted.filter((a) => a.mode === "rw").map((a) => a.path)].filter(Boolean);
  const repoDirs = () => [repo, ...mounted.map((a) => a.path)].filter(Boolean);

  // For ovnfs checkouts (--cow or existing checkouts), pass the backing source repo's
  // warm cache key so fresh checkouts reuse the cached dev shell snapshot immediately.
  let direnvSeed;
  if (!native && !isolated && repo && existsSync(join(repo, ".git")) && !lstatSync(join(repo, ".git")).isDirectory()) {
    const checkout = ovnfsCheckout(repo);
    if (checkout?.source) {
      const sourceShare = shares.find((s) => isWithin(checkout.source, s.host));
      if (sourceShare) {
        direnvSeed = {
          cacheKey: join(sourceShare.guest, relative(sourceShare.host, checkout.source)),
          cwd: join(checkout.source, relative(repo, cwd)),
        };
      }
    }
  }

  // This object is what the daemon knows about the session; `net`, `github`, and
  // `githubRepos` follow live changes.
  const session = {
    id: sessionId,
    token: randomBytes(16).toString("hex"),
    nixToken: native ? "" : ensureNixToken(vm.configDir),
    memory: isolated ? "off" : policy.memory,
    scope: policy.scope,
    isolated,
    native,
    cwd,
    portalDir: vm.portalDir,
    net: policy.net,
    github: githubAccess(policy, isolated),
    githubRepos: detectGithubRepos(repoDirs()),
    actionRoots: repoDirs(),
    services: policy.services,
  };
  // A blind session's dev shell may still need downloads. The guest closes the network for
  // good before the agent starts.
  let closeNetTo = blindRun && policy.net.kind !== "open" ? formatNetPolicy(policy.net) : undefined;
  if (closeNetTo) session.net = { kind: "open" };
  // A folder in the project that was added for reading only stays that way.
  const isReadOnlyIn = (dir, path) =>
    mounted.some((a) => a.mode === "ro" && isWithin(a.path, dir) && isWithin(path, a.path));
  const guardsFor = (dirs) =>
    dirs
      .flatMap((dir) => [
        ...gitMounts(dir),
        ...nestedGitMounts(dir).filter((mount) => !isReadOnlyIn(dir, mount.path)),
        ...guardDirenv(dir),
      ])
      .filter((mount) => existsSync(mount.path) && shares.some((share) => isWithin(mount.path, share.host)));
  const gitGuards = guardsFor(writable);
  if (
    writable.some((dir) => lstatSync(join(dir, ".git"), { throwIfNoEntry: false })?.isFile()) &&
    !gitGuards.some((mount) => isWithin(mount.path, OVNFS_STATE))
  ) {
    console.error("temenos: this checkout keeps its git data outside the sandbox, so git will not work in it");
  }
  const output = new SessionOutput(process.stdout);
  // Has the terminal bring this session back with the access it has at the moment.
  const reportResume = () => {
    if (!RESUME_TOKEN) return;
    const net = closeNetTo && session.net.kind === "open" ? policy.net : session.net;
    const flags = accessFlags({
      ...session,
      net,
      darwin: native,
      blind: blindRun,
      add: addFlags,
      services: session.services,
    });
    if (command === "shell") {
      output.insert(resumeCommand(["temenos", "shell", ...flags], cwd, RESUME_TOKEN));
    } else if (session.chat) {
      const argv = ["temenos", "omp", ...flags, "--restore", session.chat];
      output.insert(resumeCommand(argv, cwd, RESUME_TOKEN));
    }
  };
  const lease = leaseSession(session, reportResume);
  const configDir = join(vm.configDir, "sessions", sessionId);
  const mountsFor = (memory) =>
    planMounts({
      shares,
      src: SRC,
      wiki: WIKI,
      repo,
      scope: policy.scope,
      memory,
      fonts: [USER_FONTS, SYSTEM_FONTS].filter(existsSync),
      adds: mounted,
      gitGuards,
    });
  // The projects this session can change, each with its own Linux dependencies.
  const projectsIn = (mounts) =>
    writable.map((dir) => ({
      src: mounts.find((m) => m.dest === dir).src,
      dest: dir,
      deps: findDependencyDirs(dir),
    }));
  const isVisible = (path) => mountsFor(session.memory).some((m) => isWithin(path, m.dest));
  // Where the session finds a host file: in place if it can see it, else as a copy.
  const share = (path) => {
    const real = resolveBringIn(path);
    return isVisible(real) ? real : stage(real);
  };
  // From the next start on, this session can see `path`, or change it too.
  const addFolder = (path, mode) => {
    mounted.push({ path, mode });
    addFlags.push({ path, mode });
    session.githubRepos = detectGithubRepos(repoDirs());
    session.actionRoots = repoDirs();
    if (mode === "ro") return;
    writable.push(path);
    gitGuards.push(...guardsFor([path]));
  };
  let ompArgs = shareFileArgs(opts.ompArgs, share);
  let exitCode = 0;
  const terminal = process.stdin.isTTY && process.stdout.isTTY;
  // With only the output redirected, omp would see the keyboard as piped input and wait
  // for it to end.
  const stdin = process.stdin.isTTY && !terminal ? "ignore" : "inherit";
  // Closing the terminal ends this, and with it the loop below, so cleanup still runs.
  let running;
  let interrupted = false;
  for (const signal of ["SIGHUP", "SIGINT", "SIGTERM"]) {
    process.on(signal, () => {
      interrupted = true;
      running?.kill(signal);
    });
  }

  let relays;
  // Has omp, or a shell, run on macOS itself. It gets a new directory each time: what an
  // earlier one left running can still write to its own.
  const launchNative = (transcripts, mounts) => {
    const root = join(NATIVE_DIR, sessionId, randomBytes(4).toString("hex"));
    writeSessionConfig(root, { session, providers, gatewayUrl: relays.gatewayUrl });
    mkdirSync(join(root, "agent", "sessions"));
    symlinkSync(transcripts.host, join(root, "agent", "sessions", bucket));
    const dirs = {
      root,
      portal,
      sockets: join(NATIVE_DIR, sessionId, "box"),
      cache: join(NATIVE_CACHES_DIR, encodeURIComponent(repo)),
      profiles: NATIVE_PROFILES_DIR,
      transcripts: transcripts.host,
    };
    return nativeLaunch({ session, command, mounts, dirs, relays, ompArgs, cwd, repo });
  };
  const launchInVm = (transcripts, mounts) => {
    writeSessionConfig(configDir, {
      session,
      blind: Boolean(blindRun),
      providers,
      gatewayUrl: `http://127.0.0.1:${SESSION_GATEWAY_PORT}`,
    });
    const projects = projectsIn(mounts);
    const hasEnvrc = Boolean(existsSync(join(cwd, ".envrc")) || (repo && existsSync(join(repo, ".envrc"))));
    writeFileSync(
      join(configDir, "spec.json"),
      JSON.stringify({
        id: sessionId,
        token: session.token,
        command,
        home: HOME,
        cwd,
        hasEnvrc,
        direnvSeed,
        cacheKey: repo ? projects[0].src : cwd,
        projects,
        scope: isolated ? "isolated" : policy.scope,
        memory: session.memory,
        memoryDir: WIKI,
        net: closeNetTo ?? formatNetPolicy(session.net),
        closeNetTo: session.net.kind === "open" ? closeNetTo : undefined,
        github: session.github,
        services: session.services,
        gatewayPort: SESSION_GATEWAY_PORT,
        sessionProfile,
        sessionFiles,
        mounts,
        transcripts: transcripts.mount,
        ompArgs,
        overlay: !isOmpSubcommand(ompArgs),
      }),
      { mode: 0o600 },
    );
    return [SSH_BIN, ...buildSshBaseArgs(vm.runDir, privKey, { interactive: terminal }), "temenos-enter", sessionId];
  };

  try {
    await lease.connect();
    if (native) relays = await startRelays({ ...session, dir: join(NATIVE_DIR, sessionId, "box"), runDir: RUN_DIR });
    reportResume();
    for (;;) {
      const transcripts = transcriptPlan(bucket, session.memory, isolated, blindRun);
      mkdirSync(transcripts.host, { recursive: true, mode: 0o700 });
      const [program, ...args] = (native ? launchNative : launchInVm)(transcripts, mountsFor(session.memory));
      if (terminal) {
        const filter = new PasteFilter(sharePastedFiles(share));
        exitCode = await relayTerminal([program, ...args], filter, output, (child) => {
          running = child;
        });
      } else {
        exitCode = await new Promise((res) => {
          running = spawn(program, args, { stdio: [stdin, "inherit", "inherit"] });
          running.on("exit", (code, sig) => res(sig ? 128 : (code ?? 1)));
        });
      }

      closeNetTo = undefined;

      const reload =
        exitCode === RELOAD_EXIT_CODE ? takeReloadRequest(join(portal, "ctl", "reload.json")) : null;
      if (!reload) break;

      ompArgs = reload.resumeId ? ["--resume", reload.resumeId] : [];
      if (reload.memory && !isolated) {
        const allowed =
          !isAccessEscalation(session.memory, reload.memory) ||
          askHostYesNo(`temenos: enable memory (${session.memory} -> ${reload.memory})? [y/N]`);
        if (allowed) {
          const next = transcriptPlan(bucket, reload.memory, isolated);
          if (reload.resumeId && next.host !== transcripts.host) {
            carryTranscript(reload.resumeId, transcripts.host, next.host);
          }
          session.memory = reload.memory;
        }
      } else if (reload.net) {
        const allowed =
          !isNetEscalation(session.net, reload.net) ||
          askHostYesNo(
            `temenos: allow network (${formatNetPolicy(session.net)} -> ${formatNetPolicy(reload.net)})? [y/N]`,
          );
        if (allowed) session.net = reload.net;
      } else if (reload.github) {
        const prompt =
          reload.github === "rw"
            ? "temenos: let this session push and write to all your GitHub repositories? [y/N]"
            : reload.github === "ro:all"
              ? "temenos: let this session read ALL your private GitHub repositories (not just this one)? [y/N]"
              : "temenos: let this session read this project's GitHub repository? [y/N]";
        const allowed = !isAccessEscalation(session.github, reload.github) || askHostYesNo(prompt);
        if (allowed) session.github = reload.github;
      } else if (reload.addDir && !isolated) {
        const dir = requestedFolder(reload.addDir);
        const answer = dir && askHost(`temenos: share ${dir} with this session? [r]ead, read and [w]rite, or [N]o`);
        if (/^r/i.test(answer)) addFolder(dir, "ro");
        if (/^w/i.test(answer)) addFolder(dir, "rw");
        // After a "no", omp still adds the folder if the session could read it before.
        if (dir && isVisible(dir)) ompArgs.push("--add-dir", dir);
      }
      lease.update();
      reportResume();
    }
  } finally {
    lease.release();
    relays?.close();
    // After a closed tab the report stays, so that reopening the tab brings this back.
    if (RESUME_TOKEN && !interrupted) output.insert(forgetCommand(RESUME_TOKEN));
    output.flush();
    rmSync(configDir, { recursive: true, force: true });
    await vm.cleanup();
    if (blindRun) {
      console.error(`temenos: blind run ${blindRun}; its transcript is in ${join(privateSessions(bucket, blindRun), bucket)}`);
    }
    if (exitCode === 255 && !interrupted && !native) {
      console.error("temenos: lost the microVM; if this repeats, run `temenos stop` and start again");
    }
  }
  process.exit(exitCode);
}

async function cmdIn(args) {
  let cow = false;
  let targetSession = null;
  const paths = [];
  for (let i = 0; i < args.length; i++) {
    if (args[i] === "--cow") cow = true;
    else if (args[i] === "--session") targetSession = args[++i];
    else paths.push(args[i]);
  }
  if (paths.length === 0) die("usage: temenos in [--cow] [--session <id>] <path...>");

  const list = await rpcHostCtl({ op: "list" }).catch(() => ({ sessions: [] }));
  const active = list.sessions;
  const session = targetSession
    ? active.find((s) => s.id === targetSession)
    : active.find((s) => s.cwd === process.cwd()) || (active.length === 1 ? active[0] : null);

  if (!session) {
    die(
      active.length === 0
        ? "no active temenos session found"
        : `which session? (${active.map((s) => `${s.id} in ${s.cwd}`).join(", ")}); pass --session <id>`,
    );
  }

  for (const raw of paths) {
    let path = resolveBringIn(raw);
    if (cow) path = openCheckout(path, `temenos-${session.id.slice(0, 8)}-${basename(path)}`);
    const inside = session.native ? join(session.portalDir, session.id, "in") : "/in";
    console.log(`${join(inside, stageIntoPortal(session.portalDir, session.id, path))}  (session ${session.id})`);
  }
}

async function cmdNet(args) {
  const mode = args[0];
  if (!mode) die("usage: temenos net <open|llm-only|off|allow:host,...> [session-id]");
  parseNetPolicy(mode);
  const res = await rpcHostCtl({ op: "set-net", net: mode, id: args[1] || undefined });
  if (!res.ok) die(res.error || "failed to update net policy");
  if (res.unchanged) console.log(`temenos: ${res.unchanged} --darwin session(s) stay as they are; use /temenos net inside them`);
  console.log(`temenos: net -> ${res.net}${res.id ? ` (session ${res.id})` : ` (${res.updated} active session(s))`}`);
}

async function cmdGithub(args) {
  if (!args[0]) die("usage: temenos github <ro|ro:all|rw|off> [session-id]");
  const res = await rpcHostCtl({ op: "set-github", github: parseGithubAccess(args[0]), id: args[1] || undefined });
  if (!res.ok) die(res.error);
  console.log(`temenos: github -> ${res.github} (${args[1] ? `session ${args[1]}` : `${res.updated} active session(s)`})`);
}

async function cmdStatus() {
  const [warm, ...older] = warmVmDirs().map(vmPid);
  const ping = await rpcHostCtl({ op: "ping" }).catch(() => null);
  const daemon = await rpcHostCtl({ op: "list" }).catch(() => null);
  const gatewayUp = await isPortOpen(GATEWAY_PORT);

  const builds = {
    "guest image": [GUEST_LINK, GUEST_IMAGE],
    "programs   ": [PROFILE_LINK, GUEST_PROFILE],
    "dotfiles   ": [FILES_LINK, GUEST_FILES],
  };
  for (const [name, [link, expected]] of Object.entries(builds)) {
    console.log(`${name} : ${isCurrent(link, expected) ? "current" : "out of date (preparing or next launch builds it)"}`);
  }
  console.log(`llm gateway : ${gatewayUp ? `up (127.0.0.1:${GATEWAY_PORT})` : "stopped"}`);
  console.log(`host daemon : ${daemon?.ok ? `up${ping?.prepareRunning ? " (prepare running)" : ""}` : "stopped"}`);
  console.log(`warm vm     : ${warm ? `up (pid ${warm}, keepWarm=${KEEP_WARM})` : `stopped (keepWarm=${KEEP_WARM})`}`);
  for (const pid of older) if (pid) console.log(`older vm    : up (pid ${pid}), stops after its last session`);

  const sessions = daemon?.sessions || [];
  if (sessions.length === 0) {
    console.log("sessions    : none");
  } else {
    console.log("sessions    :");
    for (const s of sessions) {
      const repos = s.githubRepos?.length ? ` [${s.githubRepos.join(",")}]` : "";
      console.log(`  - ${s.id}  mem=${s.memory}  net=${s.net}  github=${s.github}${repos}  scope=${s.native ? `${s.scope} (macOS)` : s.scope}  cwd=${s.cwd}`);
      for (const [port, hostPort] of Object.entries(s.ports ?? {})) {
        console.log(`      http://localhost:${hostPort}${Number(port) === hostPort ? "" : `  (port ${port} in the session)`}`);
      }
      for (const svc of s.services ?? []) {
        console.log(`      service: ${svc}`);
      }
      for (const alert of s.githubAlerts ?? []) {
        console.log(`      alert: blocked GitHub read for ${alert.target} (${alert.reason})`);
      }
    }
  }
}

function printHelp() {
  console.log(`temenos: run omp in a NixOS microVM

Usage:
  omp [flags] [omp-args...]          Launch omp inside the warm Linux microVM
  omp-host [omp-args...]             Run omp directly on this machine, with no sandbox
  temenos shell [flags]              Drop into an interactive zsh shell inside the VM
  temenos in [--cow] <path...>       Bring host files or repos into /in of the active session
  temenos net <policy> [session]     Flip network policy live (open | llm-only | off | allow:a,b)
  temenos github <ro|ro:all|rw|off> [session]
                                     Change GitHub access live
  temenos up | stop | status         Manage the warm microVM lifecycle
  temenos prepare                    Build this configuration's image and programs (a switch does this itself)

Flags:
  --scope=cwd|src          What the session sees (default: cwd = this project; src = also ~/src, read-only)
  --memory=rw|ro|off       Bridge ~/wiki memory (default: rw)
  --no-memory              Shorthand for --memory=off (also isolates session transcripts)
  --net=<policy>           open (default) | llm-only | off | allow:host1,host2
  --walled                 Shorthand for --net=llm-only
  --github=ro|ro:all|rw|off
                           What git and gh may do as you (default: ro = scoped to this repo;
                           ro:all = read any repo; rw = push/write; off with --isolated)
  --service=<[local:]host:port>
                           Allow this session to reach an explicit host or tailnet TCP/HTTP service
  --add <path[:ro|:rw]>    Share a path under ~/src or ~/checkouts; anything else is copied to /in
  --cow                    Run inside a fresh ovnfs copy-on-write checkout
  --isolated               Boot a dedicated ephemeral microVM mounting ONLY this directory
  --blind                  Like --isolated, for evals: none of your instructions, skills, rules, or
                           dotfiles, no earlier transcripts, and only model traffic. The project's own
                           files stay as they are, AGENTS.md and Git history included; with --cow the
                           agent works on a copy. --blind=<run> --continue goes on with a run
  --darwin                 Run on macOS itself under nono, with the same limits (for Darwin-only builds).
                           With a restricted network, Nix downloads and local servers fail there too

Web servers a session starts open in your browser at the same localhost address, while its
network policy is "open". Ports: ${WEB_PORTS}.

Inside omp:
  Drop or paste a file     Share it: a copy goes to /in unless the session already sees it
  Ctrl+Alt+M               Toggle memory (rw <-> off) with host-confirmed escalation
  Ctrl+Alt+N               Cycle network policy (open -> llm-only -> off -> open)
  /temenos github ro:all   Let the session read other private GitHub repositories, once you confirm
  /temenos github rw       Let the session push and open pull requests, once you confirm
  /add-dir <folder>        Let the session read or change another project too, once you confirm
  /temenos usage           Show how much of your provider limits is used`);
}

async function main() {
  const parsed = parseCliArgs(process.argv.slice(2));
  switch (parsed.command) {
    case "help":
      printHelp();
      return;
    case "up": {
      await ensureHost("warm", undefined, { allowFallback: false });
      console.log("temenos: warm microVM is ready");
      return;
    }
    case "prepare":
      await prepareImage();
      return;
    case "retire":
      await withHostLock(() => retireOldVms(ensureSshKey()));
      return;
    case "stop": {
      adoptOldLayout();
      for (const dir of warmVmDirs()) await stopVmInDir(dir);
      stopPidFile(join(RUN_DIR, "daemon.pid"));
      console.log("temenos: stopped");
      return;
    }
    case "status":
    case "doctor":
      await cmdStatus();
      return;
    case "in":
      await cmdIn(parsed.args);
      return;
    case "net":
      await cmdNet(parsed.args);
      return;
    case "github":
      await cmdGithub(parsed.args);
      return;
    case "shell": {
      const sub = parseCliArgs(parsed.args);
      await runSession(sub.opts, "shell");
      return;
    }
    case "run":
      await runSession(parsed.opts, "omp");
      return;
  }
}

main().catch((err) => die(err.message));
