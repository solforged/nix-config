#!/usr/bin/env bun
// Host CLI and VM orchestrator for temenos. Runs on Bun for its built-in pty support.
// One warm NixOS microVM (vfkit on Darwin, cloud-hypervisor on Linux) serves every
// session. After an update, new sessions get a new one beside it, and it stops once its
// last session ends. The host decides what a session may see and writes that down as an
// ordered mount plan; the guest only applies it. Also: live bring-in (`temenos in`), live
// network switching (`temenos net`), ephemeral `--isolated` microVMs, and the native
// `--darwin` (nono) fallback.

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
import { escapePath, PasteFilter, pastedPaths } from "./paste.mjs";
import { WEB_PORTS } from "./ports.mjs";
import { forgetCommand, resumeCommand, SessionOutput } from "./resume.mjs";
import {
  accessFlags,
  addDirProblem,
  classifyCwd,
  DEFAULT_CONFIG,
  deniedOverlap,
  formatNetPolicy,
  hostOnlyOption,
  isMemoryEscalation,
  isNetEscalation,
  isOmpSubcommand,
  isWithin,
  mergePolicy,
  parseCliArgs,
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
// Transcripts of memory-off and isolated sessions, out of reach of the memo harvest.
const PRIVATE_SESSIONS_DIR = join(STATE_DIR, "sessions");
const HOST_SESSIONS_DIR = join(HOME, ".omp", "agent", "sessions");
const VMS_DIR = join(STATE_DIR, "vms");
const DISKS = ["nix-rw.img", "cache.img"];
const GUEST_LINK = join(STATE_DIR, "guest");
// The image this CLI was built with, and the flake source that builds it.
const GUEST_IMAGE = process.env.TEMENOS_GUEST_IMAGE || "";
const GUEST_FLAKE = process.env.TEMENOS_GUEST_FLAKE || "";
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
const AGENTS_FULL = process.env.TEMENOS_AGENTS_FULL || "";
const AGENTS_NOMEM = process.env.TEMENOS_AGENTS_NOMEM || "";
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
const BROKER_PORT = Number(process.env.TEMENOS_BROKER_PORT || "8765");
const GATEWAY_PORT = Number(process.env.TEMENOS_GATEWAY_PORT || "8766");
const VM_VCPU = Number(process.env.TEMENOS_VCPU || "0");
const VM_MEM = Number(process.env.TEMENOS_MEM || "0");
const RELOAD_EXIT_CODE = 42;
// Where a session finds the model gateway on its own localhost. Not a port in WEB_PORTS,
// which projects use themselves.
const SESSION_GATEWAY_PORT = 8766;
const SANDBOX_NOTE = `
# Sandbox

This session runs in a sandbox on the user's machine. While its network policy is "open", a web server listening on one of these ports opens in the user's browser at the same localhost address: ${WEB_PORTS}. Use one of them for anything the user should see, and give them the plain link. Other ports stay inside the sandbox. If the port is already in use on the user's machine, you are told which one replaces it there.

Installed dependencies are separate here: each \`node_modules\` and \`.venv\` in the project is the sandbox's own Linux copy, kept between sessions, and the user's machine has its own that you cannot see. A new copy starts empty, so run the project's install command (\`bun install\`, \`npm ci\`, \`uv sync\`) when something is missing. These directories are mount points: empty one with \`find node_modules -mindepth 1 -delete\`, because removing the directory itself fails. When you change which dependencies a project uses, tell the user to run the install on their machine too. Cargo builds into \`$CARGO_TARGET_DIR\`, not \`target\`.

The user's installed fonts are at ${USER_FONTS}${IS_DARWIN ? ` and ${SYSTEM_FONTS}` : ""}, read-only, and the browser here uses them. Many are licensed to the user alone: check a font's license before you copy its file into a project. The fonts that come with the operating system are missing, so text set in those looks different in your screenshots than in the user's browser.
`;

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
          } else if (msg.event === "chat") {
            session.chat = msg.id;
            onChange();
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
    conn.write(`${JSON.stringify({ op: "attach", ...session, net: formatNetPolicy(session.net) })}\n`);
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

// A recorded pid can outlive its VM and be reused, so check what is running there.
function vmPid(runDir) {
  const pid = readPid(join(runDir, "vm.pid"));
  if (!pidAlive(pid)) return null;
  try {
    const command = execFileSync("ps", ["-o", "command=", "-p", String(pid)], { encoding: "utf8" });
    return /vfkit|cloud-hypervisor/.test(command) ? pid : null;
  } catch {
    return null;
  }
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
// so the guest only ever names a model. Returns the providers it can serve.
async function ensureGateway() {
  if (!(await isPortOpen(BROKER_PORT))) {
    spawnHelper("broker", OMP_BIN, ["auth-broker", "serve", `--bind=127.0.0.1:${BROKER_PORT}`]);
    await waitUntil(() => isPortOpen(BROKER_PORT), 6000);
  }
  if (!(await isPortOpen(GATEWAY_PORT))) {
    spawnHelper("gateway", OMP_BIN, ["auth-gateway", "serve", `--bind=127.0.0.1:${GATEWAY_PORT}`], {
      OMP_AUTH_BROKER_URL: `http://127.0.0.1:${BROKER_PORT}`,
    });
    await waitUntil(() => isPortOpen(GATEWAY_PORT), 10000);
  }
  try {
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
function writeSessionConfig(dir, { memory, providers }) {
  rmSync(dir, { recursive: true, force: true });
  const agentDir = join(dir, "agent");
  mkdirSync(agentDir, { recursive: true, mode: 0o700 });

  const hostAgentDir = join(HOME, ".omp", "agent");
  for (const item of ["config.yml", "extensions", "themes", "rules", "commands", "skills"]) {
    const src = join(hostAgentDir, item);
    if (!existsSync(src)) continue;
    copyDereferenced(src, join(agentDir, item));
  }
  // Remove host-only macOS microphone/dictation extensions inside the Linux VM.
  // Local Glimmer extensions stay enabled and bridge over vsock via temenos-daemon.
  for (const hostOnly of ["dictation.ts", "parakeet.ts", "cache.mjs"]) {
    rmSync(join(agentDir, "extensions", hostOnly), { force: true });
  }

  const instructions = memory === "off" ? AGENTS_NOMEM : AGENTS_FULL;
  if (instructions) copyDereferenced(instructions, join(agentDir, "AGENTS.md"));
  appendFileSync(join(agentDir, "AGENTS.md"), SANDBOX_NOTE);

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
            baseUrl: `http://127.0.0.1:${SESSION_GATEWAY_PORT}`,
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

  // Synthesize a minimal unsigned gitconfig from host git identity (no 1Password signer).
  const identity = (key, fallback) => {
    try {
      return execFileSync("git", ["config", "--global", key], { encoding: "utf8" }).trim() || fallback;
    } catch {
      return fallback;
    }
  };
  writeFileSync(
    join(dir, "gitconfig"),
    `[user]\n\tname = ${identity("user.name", "temenos")}\n\temail = ${identity("user.email", "agent@temenos.local")}\n[commit]\n\tgpgsign = false\n[tag]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n[safe]\n\tdirectory = *\n`,
  );
}

// Shared secret between the host daemon and the guest's root-owned bridge, so only the
// real Nix daemon can use the Nix egress policy. Sessions never see it.
function ensureNixToken(configDir) {
  const path = join(configDir, "nix-token");
  if (!existsSync(path)) writeFileSync(path, randomBytes(16).toString("hex"), { mode: 0o600 });
  return readFileSync(path, "utf8").trim();
}

function guestImageIsCurrent() {
  return existsSync(GUEST_LINK) && realpathSync(GUEST_LINK) === GUEST_IMAGE;
}

// Builds from the flake source this CLI came from, not from a working tree that has
// moved on or that an agent is editing.
function ensureGuestImage() {
  if (!guestImageIsCurrent()) {
    mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
    console.error("temenos: building the sandbox image for this configuration (a minute or two)...");
    const build = () =>
      spawnSync("nix", ["build", "--out-link", GUEST_LINK, `${GUEST_FLAKE}#temenos-guest`], {
        stdio: "inherit",
      }).status === 0;
    // A Linux builder that runs out of disk cleans up during the build, which can delete
    // what the build is reading. The second try has the space.
    if (!build() && !build()) {
      die(
        IS_DARWIN
          ? "could not build the sandbox image. After a first switch the Linux builder needs a moment; try again, or use omp-host"
          : "could not build the sandbox image; use omp-host meanwhile",
      );
    }
  }
  const image = realpathSync(GUEST_LINK);
  return { ...JSON.parse(readFileSync(join(image, "manifest.json"), "utf8")), image };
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

// Sessions do not share a connection: with a multiplexed one, a single terminal that
// stops reading stalls every other session.
function buildSshBaseArgs(runDir, privKey, { interactive = false } = {}) {
  const args = [
    "-F",
    "/dev/null",
    "-i",
    privKey,
    "-o",
    "IdentitiesOnly=yes",
    "-o",
    "StrictHostKeyChecking=no",
    "-o",
    "UserKnownHostsFile=/dev/null",
    "-o",
    "LogLevel=ERROR",
    "-o",
    "ConnectTimeout=5",
    "-o",
    `ProxyCommand=${sshProxyCommand(runDir)}`,
  ];
  if (interactive) {
    args.push("-tt");
  } else {
    args.push("-T");
  }
  args.push("agent@temenos");
  return args;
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

async function withHostLock(run) {
  mkdirSync(RUN_DIR, { recursive: true, mode: 0o700 });
  const lock = join(RUN_DIR, "host.lock");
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

function warmShares() {
  return [
    { tag: "src", dir: SRC, guest: "/host/src" },
    { tag: "checkouts", dir: CHECKOUTS, guest: "/host/checkouts" },
    { tag: "wiki", dir: WIKI, guest: "/host/wiki" },
    { tag: "fonts", dir: USER_FONTS, guest: "/host/fonts" },
    { tag: "system-fonts", dir: SYSTEM_FONTS, guest: "/host/system-fonts" },
    { tag: "ovnfs-git", dir: join(OVNFS_STATE, "git"), guest: "/host/ovnfs-git" },
    { tag: "ovnfs-bases", dir: join(OVNFS_STATE, "bases"), guest: "/host/ovnfs-bases" },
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
// like a disk after a power cut: `sync` first, so that finished files are whole.
async function inheritDisks(from, to, privKey) {
  const busy = vmPid(from) && vmIsBusy(from, privKey);
  if (busy) {
    console.error("temenos: the sandbox was updated; open sessions keep the old one until they end");
    guestRuns(from, privKey, ["sync"], 30000);
  } else {
    await stopVmInDir(from);
  }
  for (const name of DISKS) {
    const disk = join(from, name);
    if (!existsSync(disk)) continue;
    if (busy) clonePath(disk, join(to, name));
    else renameSync(disk, join(to, name));
  }
}

function linkDaemonSockets(runDir) {
  for (const sock of ["v.sock_3128", "v.sock_4000", "v.sock_4001"]) {
    rmSync(join(runDir, sock), { force: true });
    symlinkSync(join(RUN_DIR, sock), join(runDir, sock));
  }
}

async function bootWarmVm(dir, privKey) {
  const manifest = ensureGuestImage();
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  await stopVmInDir(dir);
  const [nixDisk, cacheDisk] = DISKS.map((name) => join(dir, name));
  const last = warmVmDirs().find((other) => other !== dir);
  if (last && !existsSync(cacheDisk)) await inheritDisks(last, dir, privKey);
  ensureExt4Disk(nixDisk, "nix-rw", IS_DARWIN ? 16384 : 4096);
  ensureExt4Disk(cacheDisk, "temenos-cache", 131072);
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

// Leaves the VM of this CLI's image running, and returns its directory.
async function ensureWarmVm(privKey) {
  const dir = vmDirOf(GUEST_IMAGE);
  // Launches hold the host lock until SSH answers, so a running VM is a ready one.
  if (!vmPid(dir)) await bootWarmVm(dir, privKey);
  const now = new Date();
  utimesSync(join(dir, "vm.json"), now, now);
  await retireOldVms(privKey);
  return dir;
}

// Everything sessions share on the host. One launch at a time: racing launches would
// otherwise write different keys, or boot two VMs on the same disk images. A session that
// joins the warm VM is marked there before anything else can find that VM idle.
function ensureHost({ warmVm, sessionId }) {
  return withHostLock(async () => {
    const privKey = ensureSshKey();
    ensureNixToken(CONFIG_DIR);
    const [providers] = await Promise.all([ensureGateway(), ensureDaemon()]);
    if (!warmVm) return { manifest: ensureGuestImage(), privKey, providers };

    const runDir = await ensureWarmVm(privKey);
    if (sessionId) {
      mkdirSync(join(runDir, "sessions"), { recursive: true, mode: 0o700 });
      writeFileSync(join(runDir, "sessions", sessionId), `${process.pid}\n`);
    }
    return { runDir, privKey, providers };
  });
}

// Lets go of a session's VM. If a newer one has taken over, a process that outlives this
// one stops it, because stopping takes a while and the terminal may be closing.
function leaveWarmVm(runDir, sessionId) {
  rmSync(join(runDir, "sessions", sessionId), { force: true });
  if (warmVmDirs()[0] === runDir) return;
  spawnHelper("retire", process.execPath, [...process.execArgv, process.argv[1], "retire"]);
}

// Runs in the background after a switch, so the next launch finds the image built, and a
// VM running if there was one before.
async function prepareImage() {
  ensureGuestImage(); // Outside the lock: launches must not wait for it.
  await withHostLock(async () => {
    const privKey = ensureSshKey();
    ensureNixToken(CONFIG_DIR);
    if (warmVmDirs().some((dir) => vmPid(dir))) await ensureWarmVm(privKey);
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

// The enclosing git repository, as long as sharing it exposes no more than sharing `cwd`.
function findRepo(cwd, place) {
  for (let dir = cwd; dirname(dir) !== dir; dir = dirname(dir)) {
    if (classify(dir).kind !== place.kind) break;
    if (existsSync(join(dir, ".git"))) return dir;
  }
  return cwd;
}

function classify(dir) {
  return classifyCwd(dir, { home: HOME, roots: [SRC, CHECKOUTS].filter(existsSync), denied: DENIED });
}

// Git on the host runs programs named in a repository's config and hooks, so the guest
// may read those but not change them. Binding .git itself stops it being swapped out.
function gitMounts(repo) {
  const dotGit = join(repo, ".git");
  if (!existsSync(dotGit)) return [];
  if (lstatSync(dotGit).isDirectory()) return [{ path: dotGit, mode: "rw" }, ...guardGitDir(dotGit)];

  // An ovnfs checkout keeps its git data elsewhere. Ask ovnfs where, never the pointers
  // on disk: the agent can edit those to name another project.
  const mounts = [{ path: dotGit, mode: "ro" }];
  const checkout = ovnfsCheckout(repo);
  if (checkout) {
    const gitDir = join(OVNFS_STATE, "git", checkout.name);
    const objects = join(OVNFS_STATE, "bases", checkout.base, "objects");
    mounts.push(
      { path: gitDir, mode: "rw" },
      ...guardGitDir(gitDir),
      { path: objects, mode: "rw" },
      { path: join(objects, "info"), mode: "ro" },
      { path: join(checkout.source, ".git", "objects"), mode: "ro" },
    );
  }
  return mounts;
}

function guardGitDir(gitDir) {
  const hooks = join(gitDir, "hooks");
  if (!existsSync(hooks)) mkdirSync(hooks);
  return [join(gitDir, "config"), hooks]
    .filter((path) => existsSync(path) && !lstatSync(path).isSymbolicLink())
    .map((path) => ({ path, mode: "ro" }));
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
  return `/in/${name}`;
}

// Brought-in copies stay for a week in case the agent left something useful in /in.
// Session configs are normally removed on exit; this catches killed launches.
function sweepStale(liveIds) {
  const day = 24 * 60 * 60 * 1000;
  for (const [root, keepMs] of [
    [PORTAL_DIR, 7 * day],
    [join(CONFIG_DIR, "sessions"), day],
    [join(STATE_DIR, "iso"), day],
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

function askHostYesNo(question) {
  try {
    const answer = execFileSync(
      "sh",
      [
        "-c",
        `printf '%s ' "$1" > /dev/tty; IFS= read -r ans < /dev/tty; printf '%s' "$ans"`,
        "--",
        question,
      ],
      { encoding: "utf8" },
    );
    return /^[yY]$/.test(answer.trim());
  } catch {
    return false;
  }
}

function runDarwinNono(cwd, policy, ompArgs, add) {
  const args = ["run", "--allow-cwd"];
  if (NONO_PROFILE && existsSync(NONO_PROFILE)) {
    args.push("--profile", NONO_PROFILE);
  }
  args.push("--allow", cwd);
  if (policy.scope === "src" && existsSync(join(HOME, "src"))) {
    args.push("--read", join(HOME, "src"));
  }
  if (policy.memory === "rw" && existsSync(join(HOME, "wiki"))) {
    args.push("--allow", join(HOME, "wiki"));
  } else if (policy.memory === "ro" && existsSync(join(HOME, "wiki"))) {
    args.push("--read", join(HOME, "wiki"));
  }
  for (const extra of policy.add) {
    const abs = resolveBringIn(extra.path);
    const isDir = statSync(abs).isDirectory();
    const flag = extra.mode === "rw" ? (isDir ? "--allow" : "--allow-file") : isDir ? "--read" : "--read-file";
    args.push(flag, abs);
  }
  if (policy.net.kind === "llm-only") {
    die("--darwin has no gateway to keep to; use --net=off or --net=allow:<host,...> with it");
  } else if (policy.net.kind === "off") {
    args.push("--block-net");
  } else if (policy.net.kind === "allowlist") {
    for (const host of policy.net.hosts) {
      args.push("--allow-domain", host);
    }
  }

  const env = { ...process.env };
  const extraOmpArgs = [];
  if (policy.memory === "off") {
    env.MEMO_DISABLE = "1";
    mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
    const nomemOverlay = join(STATE_DIR, "darwin-nomem.yml");
    writeFileSync(nomemOverlay, "memories:\n  enabled: false\n");
    extraOmpArgs.push("--config", nomemOverlay);
  }

  args.push("--", OMP_BIN, ...extraOmpArgs, ...ompArgs);
  if (RESUME_TOKEN) {
    // Nothing reports which chat is open here, so the latest one comes back.
    const argv = ["temenos", "omp", ...accessFlags({ ...policy, add }), "--continue"];
    process.stdout.write(resumeCommand(argv, cwd, RESUME_TOKEN));
  }
  const child = spawn(NONO_BIN, args, { stdio: "inherit", env });
  child.on("exit", (code, sig) => {
    if (RESUME_TOKEN) process.stdout.write(forgetCommand(RESUME_TOKEN));
    process.exit(sig ? 128 : (code ?? 1));
  });
}

// Where a session's transcripts live. Memory-on sessions use the project's normal omp
// history, so the host sees them too; the others get a tree of their own.
function transcriptPlan(bucket, memory, isolated) {
  const ompSessions = join(HOME, ".omp", "agent", "sessions");
  if (memory !== "off") {
    return {
      host: join(HOST_SESSIONS_DIR, bucket),
      mount: { src: `/host/shared-sessions/${bucket}`, dest: join(ompSessions, bucket), mode: "rw" },
    };
  }
  return {
    host: join(PRIVATE_SESSIONS_DIR, bucket, bucket),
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

async function startIsolatedVm({ manifest, sessionId, repo, bucket, privKey }) {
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
  const transcripts = join(PRIVATE_SESSIONS_DIR, bucket);
  mkdirSync(transcripts, { recursive: true, mode: 0o700 });

  const nixDisk = join(root, "nix-rw.img");
  const cacheDisk = join(root, "cache.img");
  ensureExt4Disk(nixDisk, "nix-rw", 8192);
  ensureExt4Disk(cacheDisk, "temenos-cache", 8192);
  await startAndWaitVm({
    manifest,
    runDir,
    portalDir,
    shares: [
      { tag: "config", dir: configDir },
      { tag: "portal", dir: portalDir },
      { tag: "sessions", dir: transcripts },
      { tag: "work", dir: repo },
    ],
    nixDisk,
    cacheDisk,
    isolated: true,
    privKey,
  });
  return { runDir, configDir, portalDir, cleanup };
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
  const policy = loadMergedPolicy(repo, opts);
  const addFlags = opts.add.map((add) => ({ path: expandHome(add.path), mode: add.mode }));

  if (!repo && (policy.cow || policy.isolated || policy.darwin)) {
    die("--cow, --isolated, and --darwin need a project directory; cd into one first");
  }
  if (policy.cow) {
    const tag = `temenos-${basename(repo)}-${randomBytes(3).toString("hex")}`;
    const checkout = realpathSync(openCheckout(repo, tag));
    cwd = join(checkout, relative(repo, cwd));
    repo = checkout;
    place = classify(cwd);
    console.error(`temenos: working in ovnfs checkout ${tag}; bring it back with \`ovnfs land ${tag}\``);
  }
  if (policy.darwin) {
    runDarwinNono(cwd, policy, opts.ompArgs, addFlags);
    return;
  }
  if (!repo) {
    console.error("temenos: your home directory is not shared; this session starts in an empty one");
  }

  const isolated = policy.isolated || place.kind === "isolated";
  const adds = policy.add.map((add) => ({ path: resolveBringIn(add.path), mode: add.mode }));
  const mounted = isolated ? [] : adds.filter((a) => [SRC, CHECKOUTS].some((root) => isWithin(a.path, root)));
  const staged = adds.filter((a) => !mounted.includes(a));
  const unwritable = staged.find((a) => a.mode === "rw");
  if (unwritable) {
    die(`${unwritable.path} can only be copied in, not shared writable; use :ro, or start from ~/src`);
  }

  const sessionId = randomBytes(6).toString("hex");
  const { runDir, manifest, privKey, providers } = await ensureHost({ warmVm: !isolated, sessionId });
  const bucket = sessionBucket(cwd, HOME);

  let vm = {
    runDir,
    configDir: CONFIG_DIR,
    portalDir: PORTAL_DIR,
    cleanup: () => leaveWarmVm(runDir, sessionId),
  };
  if (isolated) {
    vm = await startIsolatedVm({ manifest, sessionId, repo, bucket, privKey });
  } else {
    sweepStale((await rpcHostCtl({ op: "list" })).sessions.map((s) => s.id));
  }

  const portal = join(vm.portalDir, sessionId);
  for (const dir of ["in", "ctl"]) mkdirSync(join(portal, dir), { recursive: true, mode: 0o700 });
  const stage = (path) => stageIntoPortal(vm.portalDir, sessionId, path);
  for (const add of staged) stage(add.path);

  // This object is what the daemon knows about the session; `net` follows live changes.
  const session = {
    id: sessionId,
    token: randomBytes(16).toString("hex"),
    nixToken: ensureNixToken(vm.configDir),
    memory: isolated ? "off" : policy.memory,
    scope: policy.scope,
    isolated,
    cwd,
    portalDir: vm.portalDir,
    net: policy.net,
  };
  const shares = isolated
    ? [{ host: repo, guest: "/host/work" }]
    : warmShares().map((share) => ({ host: share.dir, guest: share.guest }));
  const writable = [repo, ...mounted.filter((a) => a.mode === "rw").map((a) => a.path)].filter(Boolean);
  const guardsFor = (dirs) =>
    dirs
      .flatMap(gitMounts)
      .filter((mount) => existsSync(mount.path) && shares.some((share) => isWithin(mount.path, share.host)));
  const gitGuards = guardsFor(writable);
  if (writable.some((dir) => lstatSync(join(dir, ".git"), { throwIfNoEntry: false })?.isFile()) && gitGuards.length < 2) {
    console.error("temenos: this checkout keeps its git data outside the sandbox, so git will not work in it");
  }
  const output = new SessionOutput(process.stdout);
  // Has the terminal bring this session back with the access it has at the moment.
  const reportResume = () => {
    if (!RESUME_TOKEN) return;
    const flags = accessFlags({ ...session, add: addFlags });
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
      fonts: [USER_FONTS, SYSTEM_FONTS],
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
  // From the next start on, this session can change `path` too.
  const makeWritable = (path) => {
    mounted.push({ path, mode: "rw" });
    addFlags.push({ path, mode: "rw" });
    writable.push(path);
    gitGuards.push(...guardsFor([path]));
  };
  let ompArgs = shareFileArgs(opts.ompArgs, share);
  let exitCode = 0;
  const terminal = process.stdin.isTTY && process.stdout.isTTY;
  // With only the output redirected, omp would see the keyboard as piped input and wait
  // for it to end.
  const stdin = process.stdin.isTTY && !terminal ? "ignore" : "inherit";
  // Closing the terminal ends ssh, and with it the loop below, so cleanup still runs.
  let ssh;
  let interrupted = false;
  for (const signal of ["SIGHUP", "SIGINT", "SIGTERM"]) {
    process.on(signal, () => {
      interrupted = true;
      ssh?.kill(signal);
    });
  }

  try {
    await lease.connect();
    reportResume();
    for (;;) {
      const transcripts = transcriptPlan(bucket, session.memory, isolated);
      mkdirSync(transcripts.host, { recursive: true, mode: 0o700 });
      writeSessionConfig(configDir, { memory: session.memory, providers });
      const mounts = mountsFor(session.memory);
      const projects = projectsIn(mounts);
      writeFileSync(
        join(configDir, "spec.json"),
        JSON.stringify({
          id: sessionId,
          token: session.token,
          command,
          home: HOME,
          cwd,
          cacheKey: repo ? projects[0].src : cwd,
          projects,
          scope: isolated ? "isolated" : policy.scope,
          memory: session.memory,
          memoryDir: WIKI,
          net: formatNetPolicy(session.net),
          gatewayPort: SESSION_GATEWAY_PORT,
          mounts,
          transcripts: transcripts.mount,
          ompArgs,
          overlay: !isOmpSubcommand(ompArgs),
        }),
        { mode: 0o600 },
      );

      const sshArgs = [
        ...buildSshBaseArgs(vm.runDir, privKey, { interactive: terminal }),
        "temenos-enter",
        sessionId,
      ];
      if (terminal) {
        const filter = new PasteFilter(sharePastedFiles(share));
        exitCode = await relayTerminal([SSH_BIN, ...sshArgs], filter, output, (child) => {
          ssh = child;
        });
      } else {
        exitCode = await new Promise((res) => {
          ssh = spawn(SSH_BIN, sshArgs, { stdio: [stdin, "inherit", "inherit"] });
          ssh.on("exit", (code, sig) => res(sig ? 128 : (code ?? 1)));
        });
      }

      const reload =
        exitCode === RELOAD_EXIT_CODE ? takeReloadRequest(join(portal, "ctl", "reload.json")) : null;
      if (!reload) break;

      ompArgs = reload.resumeId ? ["--resume", reload.resumeId] : [];
      if (reload.memory && !isolated) {
        const allowed =
          !isMemoryEscalation(session.memory, reload.memory) ||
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
      } else if (reload.addDir && !isolated) {
        const dir = requestedFolder(reload.addDir);
        if (dir && askHostYesNo(`temenos: let this session change files in ${dir}? [y/N]`)) makeWritable(dir);
        // After a "no", omp still adds the folder if the session can read it.
        if (dir && isVisible(dir)) ompArgs.push("--add-dir", dir);
      }
      lease.update();
      reportResume();
    }
  } finally {
    lease.release();
    // After a closed tab the report stays, so that reopening the tab brings this back.
    if (RESUME_TOKEN && !interrupted) output.insert(forgetCommand(RESUME_TOKEN));
    output.flush();
    rmSync(configDir, { recursive: true, force: true });
    await vm.cleanup();
    if (exitCode === 255 && !interrupted) {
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
    console.log(`${stageIntoPortal(session.portalDir, session.id, path)}  (session ${session.id})`);
  }
}

async function cmdNet(args) {
  const mode = args[0];
  if (!mode) die("usage: temenos net <open|llm-only|off|allow:host,...> [session-id]");
  parseNetPolicy(mode);
  const res = await rpcHostCtl({ op: "set-net", net: mode, id: args[1] || undefined });
  if (!res.ok) die(res.error || "failed to update net policy");
  console.log(`temenos: net -> ${res.net}${res.id ? ` (session ${res.id})` : ` (${res.updated} active session(s))`}`);
}

async function cmdStatus() {
  const [warm, ...older] = warmVmDirs().map(vmPid);
  const daemon = await rpcHostCtl({ op: "list" }).catch(() => null);
  const gatewayUp = await isPortOpen(GATEWAY_PORT);

  console.log(`guest image : ${guestImageIsCurrent() ? "current" : "out of date (the next launch builds it)"}`);
  console.log(`llm gateway : ${gatewayUp ? `up (127.0.0.1:${GATEWAY_PORT})` : "stopped"}`);
  console.log(`host daemon : ${daemon?.ok ? "up" : "stopped"}`);
  console.log(`warm vm     : ${warm ? `up (pid ${warm})` : "stopped"}`);
  for (const pid of older) if (pid) console.log(`older vm    : up (pid ${pid}), stops after its last session`);

  const sessions = daemon?.sessions || [];
  if (sessions.length === 0) {
    console.log("sessions    : none");
  } else {
    console.log("sessions    :");
    for (const s of sessions) {
      console.log(`  - ${s.id}  mem=${s.memory}  net=${s.net}  scope=${s.scope}  cwd=${s.cwd}`);
      for (const [port, hostPort] of Object.entries(s.ports ?? {})) {
        console.log(`      http://localhost:${hostPort}${Number(port) === hostPort ? "" : `  (port ${port} in the session)`}`);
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
  temenos up | stop | status         Manage the warm microVM lifecycle
  temenos prepare                    Build this configuration's image (a switch does this itself)

Flags:
  --scope=src|cwd          Filesystem scope (default: src = this repo writable, ~/src read-only)
  --memory=rw|ro|off       Bridge ~/wiki memory (default: rw)
  --no-memory              Shorthand for --memory=off (also isolates session from memo harvest)
  --net=<policy>           open (default) | llm-only | off | allow:host1,host2
  --walled                 Shorthand for --net=llm-only
  --add <path[:ro|:rw]>    Share a path under ~/src or ~/checkouts; anything else is copied to /in
  --cow                    Run inside a fresh ovnfs copy-on-write checkout
  --isolated               Boot a dedicated ephemeral microVM mounting ONLY this directory
  --darwin                 Run native macOS omp under nono (for Darwin-only builds)

Web servers a session starts open in your browser at the same localhost address, while its
network policy is "open". Ports: ${WEB_PORTS}.

Inside omp:
  Drop or paste a file     Share it: a copy goes to /in unless the session already sees it
  Ctrl+Alt+M               Toggle memory (rw <-> off) with host-confirmed escalation
  Ctrl+Alt+N               Cycle network policy (open -> llm-only -> off -> open)
  /add-dir <folder>        Let the session change another project too, once you confirm
  /temenos usage           Show how much of your provider limits is used`);
}

async function main() {
  const parsed = parseCliArgs(process.argv.slice(2));
  switch (parsed.command) {
    case "help":
      printHelp();
      return;
    case "up": {
      await ensureHost({ warmVm: true });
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
