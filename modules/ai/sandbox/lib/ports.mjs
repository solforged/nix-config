// Makes a session's web servers reachable from this machine's browser at the same
// localhost address. The guest reports what it listens on; this side decides what to
// share, and only ever opens loopback listeners. Every connection starts here: the guest
// is told about it and dials back to carry it, so nothing new can be reached from inside.

import { randomBytes } from "node:crypto";
import net from "node:net";

// Ports that web development tools use, and no others. A shared port answers on this
// machine's localhost, where programs trust whatever they find: left out on purpose are
// databases, debuggers, telemetry (4317, 4318), and sign-in callbacks (1455, 8085).
export const WEB_PORTS = "3000-3099, 4000-4316, 4319-4999, 5000-5009, 5173-5199, 8000-8084, 8086-8099, 8787-8799, 8888";

const webPorts = WEB_PORTS.split(", ").flatMap((range) => {
  const [first, last = first] = range.split("-").map(Number);
  return Array.from({ length: last - first + 1 }, (_, i) => first + i);
});
const LOOPBACK = ["127.0.0.1", "::1"];
const MAX_SHARED = 32;
const DIAL_BACK_MS = 10_000;

// Connects two sockets. When one closes after finishing, the other still delivers what it
// holds; stream.pipeline() would drop that. guest/ports.mjs has the same function.
function join(a, b) {
  for (const [from, to] of [
    [a, b],
    [b, a],
  ]) {
    from.on("error", () => {});
    from.on("close", () => (from.readableEnded ? to.destroySoon() : to.destroy()));
    from.pipe(to);
  }
}

function answers(host, port) {
  return new Promise((resolve) => {
    const conn = net.connect({ host, port });
    const done = (result) => {
      conn.destroy();
      resolve(result);
    };
    conn.setTimeout(500, () => done(true));
    conn.on("connect", () => done(true));
    conn.on("error", () => done(false));
  });
}

function listen(host, port, onConnection) {
  return new Promise((resolve, reject) => {
    const server = net.createServer({ pauseOnConnect: true }, onConnection);
    server.on("error", reject);
    server.listen({ host, port }, () => resolve(server));
  });
}

// Listens on both loopback addresses, or returns null when something else has the port.
// Binding alone does not tell: macOS lets a loopback listener take over the traffic of a
// program listening on every address.
async function listenLocally(port, onConnection) {
  const busy = await Promise.all(LOOPBACK.map((host) => answers(host, port)));
  if (busy.includes(true)) return null;
  const servers = [];
  for (const host of LOOPBACK) {
    try {
      servers.push(await listen(host, port, onConnection));
    } catch (err) {
      if (host === "::1" && ["EADDRNOTAVAIL", "EAFNOSUPPORT"].includes(err.code)) continue;
      for (const server of servers) server.close();
      return null;
    }
  }
  return servers;
}

export function createPortSharer({ reserved = [] } = {}) {
  const allowed = new Set(webPorts.filter((port) => !reserved.includes(port)));
  // Host ports in use, by any session.
  const taken = new Set();
  // One change at a time, so two sessions cannot claim the same port.
  let queue = Promise.resolve();

  async function claim(port, wanted, onConnection) {
    // When the port is busy, the next free one that this session does not use itself.
    const others = [...allowed].filter((p) => !wanted.has(p));
    const later = others.filter((p) => p > port);
    for (const hostPort of [port, ...later, ...others]) {
      if (taken.has(hostPort)) continue;
      const servers = await listenLocally(hostPort, onConnection);
      if (!servers) continue;
      taken.add(hostPort);
      return { hostPort, servers };
    }
    return null;
  }

  // One session's shared ports. `send` delivers events to its guest.
  function open(send) {
    const shared = new Map();
    const waiting = new Map();
    let wanted = new Set();

    async function sync() {
      for (const [port, share] of shared) {
        if (wanted.has(port)) continue;
        for (const server of share.servers) server.close();
        for (const socket of share.sockets) socket.destroy();
        taken.delete(share.hostPort);
        shared.delete(port);
      }
      for (const port of wanted) {
        if (shared.has(port)) continue;
        const sockets = new Set();
        const claimed = await claim(port, wanted, (socket) => {
          const conn = randomBytes(8).toString("hex");
          const timer = setTimeout(() => socket.destroy(), DIAL_BACK_MS);
          sockets.add(socket);
          waiting.set(conn, { socket, timer });
          socket.on("error", () => {});
          socket.on("close", () => {
            clearTimeout(timer);
            sockets.delete(socket);
            waiting.delete(conn);
          });
          send({ event: "connect", port, conn });
        });
        if (claimed) shared.set(port, { ...claimed, sockets });
      }
      send({ event: "ports", ports: list() });
    }

    const list = () => Object.fromEntries([...shared].map(([port, share]) => [port, share.hostPort]));

    return {
      list,
      // Shares the allowed ones among `ports`, stops sharing the rest, and sends the result.
      set(ports) {
        wanted = new Set(ports.filter((port) => allowed.has(port)).slice(0, MAX_SHARED));
        queue = queue.then(sync);
        return queue;
      },
      // Joins the guest's connection, `head` already read from it, to the browser's.
      accept(conn, guest, head) {
        const entry = waiting.get(conn);
        if (!entry) {
          guest.destroy();
          return;
        }
        waiting.delete(conn);
        clearTimeout(entry.timer);
        if (head.length > 0) entry.socket.write(head);
        join(entry.socket, guest);
      },
    };
  }

  return { open };
}
