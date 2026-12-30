// Inside-precinct control extension for temenos.
// Active only when TEMENOS_SESSION_ID is set (inside a temenos microVM).
//
// Keybinds:
//   Ctrl+Alt+M : Toggle memory (rw <-> off) via host-confirmed session reload
//   Ctrl+Alt+N : Cycle network policy (open -> llm-only -> off -> open;
//                downgrades apply live with zero restart, upgrades ask host)
//
// The session's web servers open in the host's browser at the same port. When a port is
// taken there, this tells the agent and the user which one replaces it.

import { existsSync, writeFileSync } from "node:fs";
import net from "node:net";
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";

const RELOAD_EXIT_CODE = 42;
const NET_CYCLE = ["open", "llm-only", "off"] as const;

function rpcCtrl(sockPath: string, payload: Record<string, unknown>): Promise<Record<string, unknown>> {
  return new Promise((resolve, reject) => {
    const conn = net.createConnection(sockPath);
    let data = "";
    conn.setEncoding("utf8");
    conn.on("error", reject);
    conn.on("connect", () => {
      conn.write(`${JSON.stringify(payload)}\n`);
    });
    conn.on("data", chunk => {
      data += chunk;
      const idx = data.indexOf("\n");
      if (idx !== -1) {
        conn.end();
        try {
          resolve(JSON.parse(data.slice(0, idx)));
        } catch (err) {
          reject(err);
        }
      }
    });
  });
}

// The host port of each web server running in this session right now.
function sharedPorts(sockPath: string): Promise<Record<string, number>> {
  const { promise, resolve } = Promise.withResolvers<Record<string, number>>();
  const conn = net.createConnection(sockPath);
  let data = "";
  conn.setEncoding("utf8");
  conn.setTimeout(2000, () => conn.destroy());
  conn.on("error", () => {});
  conn.on("data", chunk => {
    data += chunk;
  });
  conn.on("close", () => {
    try {
      resolve(JSON.parse(data));
    } catch {
      resolve({}); // Not running, or no answer in time.
    }
  });
  return promise;
}

function triggerHostReload(reloadFile: string, payload: Record<string, unknown>, ctx: ExtensionContext): void {
  // omp saves a chat with its first message; before that there is nothing to resume.
  const file = ctx.sessionManager.getSessionFile();
  const resumeSessionId = file && existsSync(file) ? ctx.sessionManager.getSessionId() : undefined;
  writeFileSync(reloadFile, JSON.stringify({ ...payload, resumeSessionId }));
  // Hand control back to the host `temenos` wrapper, which applies downgrades
  // immediately or confirms upgrades on /dev/tty before resuming this session.
  process.exit(RELOAD_EXIT_CODE);
}

// Compact monochrome precinct badge matching Tern's native composer facts.
// Default warm session (src, rw, open) renders as a single outline hexagon `⬡`;
// active restrictions appear beside it (`⬡ ⊘mem · llm`, `⬢ iso · ⊘net`, etc.).
function formatPrecinctBadge(scope: string, memory: string, netPolicy: string): string {
  const icon = scope === "isolated" ? "⬢" : "⬡";
  const tags: string[] = [];

  if (scope === "isolated") {
    tags.push("iso");
  } else {
    if (scope === "cwd") tags.push("repo");
    if (memory === "off") tags.push("⊘mem");
    else if (memory === "ro") tags.push("mem:ro");
  }

  if (netPolicy === "llm-only") {
    tags.push("llm");
  } else if (netPolicy === "off") {
    tags.push("⊘net");
  } else if (netPolicy.startsWith("allow:")) {
    const count = netPolicy.slice(6).split(",").filter(Boolean).length;
    tags.push(`+${count}`);
  }

  return tags.length > 0 ? `${icon} ${tags.join(" · ")}` : icon;
}

export default function temenosExtension(pi: ExtensionAPI): void {
  const sessionId = process.env.TEMENOS_SESSION_ID;
  if (!sessionId) return;

  const ctlSock = process.env.TEMENOS_CTL_SOCK || "/run/box/ctrl.sock";
  const reloadFile = process.env.TEMENOS_RELOAD_FILE || "/run/box-ctl/reload.json";

  let currentMem = process.env.TEMENOS_MEMORY || "rw";
  let currentNet = process.env.TEMENOS_NET || "open";
  const currentScope = process.env.TEMENOS_SCOPE || "src";

  const announced = new Set<string>();

  // Web servers whose port was taken on the host, reported once each.
  async function movedPorts(ctx: ExtensionContext): Promise<string | undefined> {
    const ports = await sharedPorts(process.env.TEMENOS_PORTS_SOCK || "/run/box-ports.sock");
    const moved = Object.entries(ports).filter(
      ([port, hostPort]) => Number(port) !== hostPort && !announced.has(`${port} ${hostPort}`),
    );
    if (moved.length === 0) return undefined;
    for (const [port, hostPort] of moved) announced.add(`${port} ${hostPort}`);
    if (ctx.agent.kind === "main") {
      for (const [port, hostPort] of moved) {
        ctx.ui.notify(`Port ${port} is in use on your machine; this session's is at http://localhost:${hostPort}`, "info");
      }
    }
    return moved
      .map(
        ([port, hostPort]) =>
          `Port ${port} is already in use on the user's machine, so your server on ${port} opens there at http://localhost:${hostPort}. Give the user that link; keep using ${port} yourself.`,
      )
      .join("\n");
  }

  function updateBadge(ctx: ExtensionContext) {
    const ui = ctx.ui as { setStatus?: (key: string, text: string | undefined) => void };
    ui?.setStatus?.("temenos", formatPrecinctBadge(currentScope, currentMem, currentNet));
  }

  async function refreshStatus(ctx: ExtensionContext) {
    try {
      const res = await rpcCtrl(ctlSock, { op: "status" });
      if (res.ok) {
        if (typeof res.memory === "string") currentMem = res.memory;
        if (typeof res.net === "string") currentNet = res.net;
      }
    } catch {
      // Fall back to startup env state if control socket is transiently unavailable.
    }
    updateBadge(ctx);
  }

  async function applyMemory(target: string, ctx: ExtensionContext) {
    if (currentScope === "isolated") {
      ctx.ui.notify("Isolated microVMs have no ~/wiki share; launch without --isolated to toggle memory.", "warning");
      return;
    }
    ctx.ui.notify(`temenos: reloading session with memory=${target}...`, "info");
    triggerHostReload(reloadFile, { action: "memory", value: target }, ctx);
  }

  async function applyNet(target: string, ctx: ExtensionContext) {
    try {
      const res = await rpcCtrl(ctlSock, { op: "set-net", net: target });
      if (res.ok) {
        currentNet = typeof res.net === "string" ? res.net : target;
        updateBadge(ctx);
        ctx.ui.notify(`temenos: net -> ${currentNet} (live)`, "info");
        return;
      }
      if (res.requiresHostConfirm) {
        ctx.ui.notify(`temenos: confirming net -> ${target} on host...`, "info");
        triggerHostReload(reloadFile, { action: "net", value: target }, ctx);
        return;
      }
      ctx.ui.notify(`temenos: ${res.error || "failed to change net policy"}`, "error");
    } catch (err) {
      ctx.ui.notify(`temenos: control socket error (${err instanceof Error ? err.message : err})`, "error");
    }
  }

  // Tells the host which chat is open, so that the terminal can bring it back later. A
  // new chat has nothing to bring back until omp has saved it.
  let reportedChat: string | undefined;
  async function reportChat(ctx: ExtensionContext) {
    if (ctx.agent.kind !== "main") return;
    const id = ctx.sessionManager.getSessionId();
    const file = ctx.sessionManager.getSessionFile();
    if (id === reportedChat || !file || !existsSync(file)) return;
    try {
      if ((await rpcCtrl(ctlSock, { op: "chat", id })).ok) reportedChat = id;
    } catch {
      // The next event tries again.
    }
  }

  pi.on("session_start", async (_event, ctx) => {
    await refreshStatus(ctx);
    await reportChat(ctx);
  });
  pi.on("session_switch", async (_event, ctx) => {
    await reportChat(ctx);
  });

  pi.on("tool_result", async (_event, ctx) => {
    await reportChat(ctx);
    const additionalContext = await movedPorts(ctx);
    return additionalContext ? { additionalContext } : undefined;
  });
  pi.on("agent_end", async (_event, ctx) => {
    await reportChat(ctx);
    await movedPorts(ctx);
  });

  pi.registerShortcut("ctrl+alt+m", {
    description: "Toggle temenos memory bridge (rw <-> off)",
    handler: async ctx => {
      const next = currentMem === "off" ? "rw" : "off";
      await applyMemory(next, ctx);
    },
  });

  pi.registerShortcut("ctrl+alt+n", {
    description: "Cycle temenos network policy (open -> llm-only -> off)",
    handler: async ctx => {
      const idx = NET_CYCLE.indexOf(currentNet as (typeof NET_CYCLE)[number]);
      const next = NET_CYCLE[(idx + 1) % NET_CYCLE.length];
      await applyNet(next, ctx);
    },
  });

  pi.registerCommand("temenos", {
    description: "Inspect or change temenos precinct policy (status | mem <rw|ro|off> | net <policy>)",
    handler: async (args, ctx) => {
      const parts = args.trim().split(/\s+/).filter(Boolean);
      const sub = parts[0] || "status";
      if (sub === "status") {
        await refreshStatus(ctx);
        ctx.ui.notify(
          `temenos ${sessionId}: scope=${currentScope} mem=${currentMem} net=${currentNet}`,
          "info",
        );
        return;
      }
      if (sub === "mem" || sub === "memory") {
        const next = parts[1] || (currentMem === "off" ? "rw" : "off");
        await applyMemory(next, ctx);
        return;
      }
      if (sub === "net") {
        const next = parts[1];
        if (!next) {
          ctx.ui.notify("usage: /temenos net <open|llm-only|off|allow:host,...>", "warning");
          return;
        }
        await applyNet(next, ctx);
        return;
      }
      ctx.ui.notify("usage: /temenos [status | mem <rw|ro|off> | net <policy>]", "warning");
    },
  });
}
