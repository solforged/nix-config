#!/usr/bin/env node
// Guest entrypoint invoked over vsock-SSH (`temenos-enter <session-id>`).
// Applies the host-authored session in /host/config/sessions/<id>: opens the session's
// vsock bridges through guestd, copies its agent config, and runs omp (or a shell) in a
// bubblewrap namespace holding exactly the host's mount plan. Policy lives on the host.

import { spawn } from "node:child_process";
import { cpSync, existsSync, lstatSync, mkdirSync, readFileSync, readlinkSync, rmSync } from "node:fs";
import net from "node:net";
import { join } from "node:path";

const RUN_DIR = "/run/temenos";
const BWRAP_BIN = process.env.BWRAP_BIN || "bwrap";
const SOCAT_BIN = process.env.SOCAT_BIN || "socat";
const OMP_BIN = process.env.OMP_BIN || "omp";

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
  args.push(["--ro-bind", join(configDir, "gitconfig"), join(spec.home, ".gitconfig")]);
  args.push(["--ro-bind", join(configDir, "overlay.yml"), "/run/box-overlay.yml"]);
  for (const { src, dest, mode } of [...spec.mounts, spec.transcripts]) {
    args.push([mode === "rw" ? "--bind" : "--ro-bind", src, dest]);
  }

  const portal = join("/host/portal", spec.id);
  args.push(["--bind", join(portal, "in"), "/in"]);
  args.push(["--bind", join(portal, "ctl"), "/run/box-ctl"]);
  args.push(["--bind", socksDir, "/run/box"]);

  // Public package downloads are shared; build output and tool caches can quote a
  // project's own files, so each project sees only its own.
  const caches = {
    CARGO_TARGET_DIR: `/cache/cargo/${spec.cacheKey}`,
    XDG_CACHE_HOME: `/cache/xdg/${spec.cacheKey}`,
    UV_CACHE_DIR: "/cache/uv",
    BUN_INSTALL_CACHE_DIR: "/cache/bun",
    NPM_CONFIG_CACHE: "/cache/npm",
  };
  for (const dir of Object.values(caches)) {
    mkdirSync(dir, { recursive: true });
    args.push(["--bind", dir, dir]);
  }

  const proxy = "http://127.0.0.1:3128";
  const env = {
    HOME: spec.home,
    USER: "agent",
    LOGNAME: "agent",
    SHELL: "/run/current-system/sw/bin/zsh",
    TERM: process.env.TERM || "xterm-256color",
    COLORTERM: process.env.COLORTERM || "truecolor",
    LANG: process.env.LANG || "C.UTF-8",
    PATH: "/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin",
    HTTP_PROXY: proxy,
    HTTPS_PROXY: proxy,
    ALL_PROXY: proxy,
    NO_PROXY: "127.0.0.1,localhost",
    http_proxy: proxy,
    https_proxy: proxy,
    no_proxy: "127.0.0.1,localhost",
    PI_CODING_AGENT_DIR: agentHome,
    ...caches,
    ...(spec.memory === "off" ? { MEMO_DISABLE: "1" } : { MEMORY_DIR: spec.memoryDir }),
    TEMENOS_SESSION_ID: spec.id,
    TEMENOS_MEMORY: spec.memory,
    TEMENOS_NET: spec.net,
    TEMENOS_SCOPE: spec.scope,
    TEMENOS_CTL_SOCK: "/run/box/ctrl.sock",
    TEMENOS_RELOAD_FILE: "/run/box-ctl/reload.json",
  };
  args.push(["--clearenv"], ...Object.entries(env).map(([k, v]) => ["--setenv", k, v]));
  args.push(["--chdir", spec.cwd]);
  return args.flat();
}

function innerScript({ command, overlay }) {
  const relay = (port, sock) =>
    `${SOCAT_BIN} TCP-LISTEN:${port},bind=127.0.0.1,reuseaddr,fork UNIX-CONNECT:/run/box/${sock}.sock 2>/dev/null &`;
  return [
    relay(3128, "proxy"),
    relay(4000, "gateway"),
    command === "shell" ? `exec zsh -l "$@"` : `exec ${OMP_BIN} ${overlay ? "--config /run/box-overlay.yml " : ""}"$@"`,
  ].join("\n");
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

  const { dir: socksDir } = await rpcGuestd({ op: "register", id, token: spec.token });
  try {
    const args = bwrapArgs(spec, { agentDir, socksDir, configDir });
    process.exitCode = await new Promise((res, rej) => {
      const child = spawn(
        BWRAP_BIN,
        [...args, "--", "bash", "-c", innerScript(spec), "temenos-inner", ...spec.ompArgs],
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
