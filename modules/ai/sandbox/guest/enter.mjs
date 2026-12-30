#!/usr/bin/env node
// Guest entrypoint invoked over vsock-SSH (`temenos-enter <session-id>`).
// Applies the host-authored session in /host/config/sessions/<id>: opens the session's
// vsock bridges through guestd, copies its agent config, and runs omp (or a shell) in a
// bubblewrap namespace holding exactly the host's mount plan. Policy lives on the host.

import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { copyFileSync, cpSync, existsSync, lstatSync, mkdirSync, readdirSync, readFileSync, readlinkSync, rmSync } from "node:fs";
import net from "node:net";
import { basename, join } from "node:path";

const RUN_DIR = "/run/temenos";
// What the sandbox built or installed for each project, in a directory named after the
// project's path in this VM. All of it can be made again.
const STORES_DIR = "/cache/projects";
const BWRAP_BIN = process.env.BWRAP_BIN || "bwrap";
const SOCAT_BIN = process.env.SOCAT_BIN || "socat";
// Where Home Manager expects the user's programs; guest.nix links it to /run/box-home.
const PROFILE = process.env.SESSION_PROFILE;

function rpcGuestd(payload) {
  return new Promise((res, rej) => {
    const conn = net.createConnection(join(RUN_DIR, "guestd.sock"));
    let data = "";
    conn.setEncoding("utf8");
    conn.on("error", rej);
    conn.on("connect", () => conn.write(`${JSON.stringify(payload)}\n`));
    conn.on("data", (chunk) => {
      data += chunk;
      const idx = data.indexOf("\n");
      if (idx === -1) return;
      conn.end();
      const reply = JSON.parse(data.slice(0, idx));
      if (reply.ok) res(reply);
      else rej(new Error(reply.error || "guestd error"));
    });
  });
}

const storeOf = (path) => join(STORES_DIR, encodeURIComponent(path));

// Deletes the stores of projects that are gone, such as finished ovnfs checkouts. It runs
// beside the session; if cut short, the next session continues.
function pruneStores() {
  const stale = readdirSync(STORES_DIR).filter((name) => {
    const path = decodeURIComponent(name);
    if (!path.startsWith("/host/") || existsSync(path)) return false;
    // An empty share is one that did not mount, which says nothing about its projects.
    return readdirSync(path.split("/").slice(0, 3).join("/")).length > 0;
  });
  if (stale.length === 0) return;
  spawn("rm", ["-rf", "--", ...stale.map((name) => join(STORES_DIR, name))], {
    detached: true,
    stdio: "ignore",
  }).unref();
}

function bwrapArgs(spec, { agentDir, socksDir, configDir }) {
  const agentHome = join(spec.home, ".omp", "agent");
  const args = [
    ["--unshare-pid", "--unshare-net", "--unshare-ipc", "--unshare-uts", "--die-with-parent"],
    ["--proc", "/proc"],
    ["--dev", "/dev"],
    ["--tmpfs", "/tmp"],
    ["--tmpfs", "/run"],
    ["--ro-bind", "/nix", "/nix"],
    ["--ro-bind", "/etc", "/etc"],
    ["--ro-bind", "/run/current-system", "/run/current-system"],
  ];
  for (const dir of ["/usr", "/bin", "/lib", "/lib64"]) {
    if (!existsSync(dir)) continue;
    args.push(
      lstatSync(dir).isSymbolicLink() ? ["--symlink", readlinkSync(dir), dir] : ["--ro-bind", dir, dir],
    );
  }

  // An empty home at the host's own path, holding only what the plan mounts into it.
  args.push(["--tmpfs", spec.home]);
  args.push(["--bind", agentDir, agentHome]);
  args.push(["--ro-bind", join(configDir, "overlay.yml"), "/run/box-overlay.yml"]);
  for (const { src, dest, mode } of [...spec.mounts, spec.transcripts]) {
    args.push([mode === "rw" ? "--bind" : "--ro-bind", src, dest]);
  }
  const bindStore = (src, dest) => {
    mkdirSync(src, { recursive: true });
    args.push(["--bind", src, dest]);
  };
  for (const { src, dest, deps } of spec.projects) {
    for (const dir of deps) bindStore(join(storeOf(src), "deps", dir), join(dest, dir));
  }

  const portal = join("/host/portal", spec.id);
  args.push(["--bind", join(portal, "in"), "/in"]);
  args.push(["--bind", join(portal, "ctl"), "/run/box-ctl"]);
  args.push(["--bind", socksDir, "/run/box"]);
  if (existsSync("/host/user-fonts")) {
    args.push(["--ro-bind", "/host/user-fonts", "/run/temenos-fonts"]);
  }
  if (spec.sessionProfile && spec.sessionFiles) {
    args.push(["--dir", "/run/box-home"]);
    args.push(["--symlink", spec.sessionProfile, "/run/box-home/profile"]);
    args.push(["--symlink", spec.sessionFiles, "/run/box-home/files"]);
  } else {
    args.push(["--symlink", spec.sessionHome, "/run/box-home"]);
  }

  // Each project has its own: a session could plant code in what another one runs, and
  // caches can quote the files they were made from.
  const store = storeOf(spec.cacheKey);
  for (const name of ["bun", "cargo", "npm", "uv"]) bindStore(join(store, name), `/cache/${name}`);
  // Tool caches can also hold what a session looked at, so memory-off ones stay apart.
  bindStore(join(store, spec.memory === "off" ? "xdg-private" : "xdg"), "/cache/xdg");
  // At the same path as outside: Nix keeps the dev shells that are linked from here.
  const direnvDir = join(store, "direnv");
  bindStore(direnvDir, direnvDir);

  // For --cow (ovnfs) checkouts, seed the initial dev shell snapshot read-only from the
  // backing source repo so fresh checkouts open immediately without a cold build.
  const cwdHash = createHash("sha1").update(spec.cwd).digest("hex");
  const layoutDir = join(direnvDir, cwdHash);
  mkdirSync(layoutDir, { recursive: true });
  const envSnapshot = join(layoutDir, "temenos-env.sh");
  if (!existsSync(envSnapshot) && spec.direnvSeed?.cacheKey && spec.direnvSeed?.cwd) {
    const seedHash = createHash("sha1").update(spec.direnvSeed.cwd).digest("hex");
    const seedSnapshot = join(storeOf(spec.direnvSeed.cacheKey), "direnv", seedHash, "temenos-env.sh");
    if (existsSync(seedSnapshot)) {
      try {
        copyFileSync(seedSnapshot, envSnapshot);
      } catch {
        // Seed is best-effort; background refresh builds fresh if needed.
      }
    }
  }

  const hasEnvrc = Boolean(spec.hasEnvrc);
  const hybridDevShell = spec.command !== "shell" && !spec.closeNetTo && hasEnvrc;
  const devShellState = "/run/box-devshell";
  if (hybridDevShell) {
    args.push(["--tmpfs", devShellState]);
    args.push(["--ro-bind", join(import.meta.dirname, "devshell-hook.sh"), join(devShellState, "hook.sh")]);
  }
  const caches = {
    // Below the mount point, so that `cargo clean` can delete it.
    CARGO_TARGET_DIR: "/cache/cargo/target",
    XDG_CACHE_HOME: "/cache/xdg",
    UV_CACHE_DIR: "/cache/uv",
    UV_PYTHON_INSTALL_DIR: "/cache/uv/python",
    // uv cannot hard-link between two mounts, and warns about it each time.
    UV_LINK_MODE: "copy",
    BUN_INSTALL_CACHE_DIR: "/cache/bun",
    NPM_CONFIG_CACHE: "/cache/npm",
  };

  const proxy = "http://127.0.0.1:3128";
  const env = {
    HOME: spec.home,
    // The host's name for the user, which NixOS looks programs up by.
    USER: basename(PROFILE),
    LOGNAME: basename(PROFILE),
    SHELL: "/run/current-system/sw/bin/zsh",
    TERM: process.env.TERM || "xterm-256color",
    COLORTERM: process.env.COLORTERM || "truecolor",
    LANG: process.env.LANG || "C.UTF-8",
    PATH: "/run/current-system/sw/bin",
    HTTP_PROXY: proxy,
    HTTPS_PROXY: proxy,
    ALL_PROXY: proxy,
    NO_PROXY: "127.0.0.1,localhost",
    http_proxy: proxy,
    https_proxy: proxy,
    no_proxy: "127.0.0.1,localhost",
    // For omp's browser tool. Its pages load through the session's network policy too.
    PUPPETEER_EXECUTABLE_PATH: `${PROFILE}/bin/chromium`,
    PUPPETEER_PROXY: proxy,
    PI_CODING_AGENT_DIR: agentHome,
    // Not a secret: gh wants one before it asks, and the host replaces it.
    GH_TOKEN: "temenos-session",
    TEMENOS_DIRENV_DIR: direnvDir,
    // Nix keeps what running programs name in their environment.
    TEMENOS_HOME: spec.sessionProfile || spec.sessionHome,
    ...(spec.sessionFiles ? { TEMENOS_FILES: spec.sessionFiles } : {}),
    ...(hybridDevShell
      ? {
          TEMENOS_DEVSHELL_DIR: layoutDir,
          TEMENOS_DEVSHELL_STATE: devShellState,
          TEMENOS_DEVSHELL_CWD: spec.cwd,
          BASH_ENV: join(devShellState, "hook.sh"),
        }
      : {}),
    ...(Array.isArray(spec.services) && spec.services.length > 0
      ? { TEMENOS_SERVICES: JSON.stringify(spec.services) }
      : {}),
    ...caches,
    ...(spec.memory === "off" ? { MEMO_DISABLE: "1" } : { MEMORY_DIR: spec.memoryDir }),
    TEMENOS_SESSION_ID: spec.id,
    TEMENOS_MEMORY: spec.memory,
    TEMENOS_NET: spec.net,
    TEMENOS_GITHUB: spec.github,
    TEMENOS_SCOPE: spec.scope,
    TEMENOS_GATEWAY_URL: `http://127.0.0.1:${spec.gatewayPort}`,
    TEMENOS_CTL_SOCK: "/run/box/ctrl.sock",
    BULLA_HUB_SOCKET: "/run/box/bulla.sock",
    TEMENOS_PORTS_SOCK: "/run/box-ports.sock",
    TEMENOS_RELOAD_FILE: "/run/box-ctl/reload.json",
  };
  args.push(["--clearenv"], ...Object.entries(env).map(([k, v]) => ["--setenv", k, v]));
  args.push(["--chdir", spec.cwd]);
  return { args: args.flat(), caches, hybridDevShell, layoutDir, devShellState };
}

// Closes the network that was open for the dev shell, or ends the session.
const closeNet = (policy) => [
  `${process.execPath} ${join(import.meta.dirname, "close-net.mjs")} '${policy}' ||`,
  "  { echo 'temenos: could not close the network, so the session did not start' >&2; exit 1; }",
];

function innerScript({ command, overlay, gatewayPort, closeNetTo }, { caches, hybridDevShell, layoutDir, devShellState }) {
  const relay = (port, sock) =>
    `${SOCAT_BIN} TCP-LISTEN:${port},bind=127.0.0.1,reuseaddr,fork UNIX-CONNECT:/run/box/${sock}.sock 2>/dev/null &`;
  const refreshBin = join(import.meta.dirname, "devshell-refresh.sh");
  const envFile = join(layoutDir, "temenos-env.sh");
  const baseEnvFile = join(devShellState, "base-env.sh");
  const ompExec = `exec ${PROFILE}/bin/omp ${overlay ? "--config /run/box-overlay.yml " : ""}"$@"`;

  const common = [
    relay(3128, "proxy"),
    relay(gatewayPort, "gateway"),
    // In its own terminal session, so Ctrl+C in a shell does not reach it.
    `setsid ${process.execPath} ${join(import.meta.dirname, "ports.mjs")} >/dev/null 2>&1 &`,
    // What Home Manager's activation does on other hosts, and then a login.
    `cp -rP --no-preserve=mode /run/box-home/files/. "$HOME"`,
    ". /etc/set-environment",
    `. ${PROFILE}/etc/profile.d/hm-session-vars.sh`,
    ...Object.entries(caches).map(([name, dir]) => `export ${name}=${dir}`),
  ];

  if (command === "shell" && !closeNetTo) {
    return [...common, `exec zsh -l "$@"`].join("\n");
  }

  if (hybridDevShell) {
    return [
      ...common,
      // Ensure non-interactive zsh subshells pick up the refreshed dev shell too.
      `if [ -L "$HOME/.zshenv" ]; then cp --remove-destination "$(readlink -f "$HOME/.zshenv")" "$HOME/.zshenv" && chmod u+w "$HOME/.zshenv"; fi`,
      `printf '\\n[ -f %s/hook.sh ] && . %s/hook.sh\\n' '${devShellState}' '${devShellState}' >> "$HOME/.zshenv"`,
      // Capture clean base PATH before loading any cached dev shell so background
      // refreshes always evaluate cleanly from the base environment.
      `printf 'export PATH=%q\\n' "$PATH" > '${baseEnvFile}'`,
      `TEMENOS_DEVSHELL_BASE_ENV='${baseEnvFile}' setsid bash '${refreshBin}' </dev/null >/dev/null 2>&1 &`,
      // Load cached dev shell immediately (~5ms) when available so omp opens with project tools.
      `if [ -f '${envFile}' ]; then _p="$BASH_ENV"; unset BASH_ENV; . '${envFile}' 2>/dev/null || true; export BASH_ENV="$_p"; unset _p; fi`,
      ompExec,
    ].join("\n");
  }

  if (closeNetTo) {
    // Blind sessions close the network after the dev shell loads, so this stays synchronous.
    return [
      ...common,
      `{ sleep 2; echo "temenos: preparing this project's dev shell; Ctrl+C starts without it" >&2; } &`,
      "note=$!",
      "trap : INT",
      `eval "$(direnv export bash)"`,
      "trap - INT",
      "kill $note 2>/dev/null",
      ...closeNet(closeNetTo),
      command === "shell" ? `exec zsh -l "$@"` : ompExec,
    ].join("\n");
  }

  // No .envrc in this project: open omp directly.
  return [...common, ompExec].join("\n");
}

async function main() {
  const id = process.argv[2] || "";
  if (!/^[a-f0-9]{12}$/.test(id)) throw new Error("usage: temenos-enter <session-id>");
  const configDir = join("/host/config/sessions", id);
  const spec = JSON.parse(readFileSync(join(configDir, "spec.json"), "utf8"));

  const sessionDir = join(RUN_DIR, "s", id);
  const agentDir = join(sessionDir, "agent");
  rmSync(agentDir, { recursive: true, force: true });
  mkdirSync(sessionDir, { recursive: true, mode: 0o700 });
  cpSync(join(configDir, "agent"), agentDir, { recursive: true });

  pruneStores();
  const { dir: socksDir } = await rpcGuestd({ op: "register", id, token: spec.token });
  try {
    const launch = bwrapArgs(spec, { agentDir, socksDir, configDir });
    process.exitCode = await new Promise((res, rej) => {
      const child = spawn(
        BWRAP_BIN,
        [...launch.args, "--", "bash", "-c", innerScript(spec, launch), "temenos-inner", ...spec.ompArgs],
        { stdio: "inherit" },
      );
      child.on("exit", (code, signal) => res(signal ? 128 : code));
      // Without a terminal nothing signals this side when the host goes away, and the
      // agent would keep working unattended.
      const sshd = process.ppid;
      setInterval(() => process.ppid === sshd || child.kill("SIGKILL"), 500).unref();
      child.on("error", rej);
    });
  } finally {
    await rpcGuestd({ op: "unregister", id });
    rmSync(sessionDir, { recursive: true, force: true });
  }
}

main().catch((err) => {
  console.error(`temenos-enter: ${err.message}`);
  process.exit(1);
});
