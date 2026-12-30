// Connects a --darwin session to temenos-daemon, as guestd.mjs does for sessions in a VM: the
// same sockets, on which every connection carries the session's identity.

import { randomBytes } from "node:crypto";
import { chmodSync, mkdirSync } from "node:fs";
import net from "node:net";
import { join } from "node:path";

const DAEMON_SOCKETS = {
  proxy: "v.sock_3128",
  gateway: "v.sock_4000",
  ctrl: "v.sock_4001",
  bulla: "v.sock_4002",
};

// Any web page can send requests to a port on this machine, so the model gateway asks for a
// secret in front of the path. Returns the request without it, or null if it is missing.
export function openPath(head, secret) {
  const [, method, rest] = /^([A-Z]+) \/([^]*)$/.exec(head) ?? [];
  return rest?.startsWith(`${secret}/`) ? `${method} ${rest.slice(secret.length)}` : null;
}

export async function startRelays({ dir, runDir, id, token }) {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const servers = [];
  const open = new Set();

  const carry = (client, name, head = "") => {
    const daemon = net.connect(join(runDir, DAEMON_SOCKETS[name]));
    for (const [from, to] of [
      [client, daemon],
      [daemon, client],
    ]) {
      from.on("error", () => {});
      from.on("close", () => (from.readableEnded ? to.destroySoon() : to.destroy()));
    }
    daemon.write(`SESSION ${id} ${token}\n`);
    daemon.write(head, "latin1");
    client.pipe(daemon);
    daemon.pipe(client);
  };

  const listen = async (address, onConnection) => {
    const server = net.createServer((client) => {
      open.add(client);
      client.on("close", () => open.delete(client));
      client.on("error", () => {});
      onConnection(client);
    });
    servers.push(server);
    await new Promise((resolve, reject) => server.on("error", reject).listen(address, resolve));
    return server.address();
  };

  for (const name of Object.keys(DAEMON_SOCKETS)) {
    const path = join(dir, `${name}.sock`);
    await listen({ path }, (client) => carry(client, name));
    chmodSync(path, 0o600);
  }

  const secret = randomBytes(16).toString("hex");
  const proxy = await listen({ host: "127.0.0.1", port: 0 }, (client) => carry(client, "proxy"));
  const gateway = await listen({ host: "127.0.0.1", port: 0 }, (client) => {
    client.once("data", (chunk) => {
      const head = openPath(chunk.toString("latin1"), secret);
      if (head === null) client.destroy();
      else carry(client, "gateway", head);
    });
  });

  return {
    proxyPort: proxy.port,
    gatewayPort: gateway.port,
    gatewayUrl: `http://127.0.0.1:${gateway.port}/${secret}`,
    close() {
      for (const server of servers) server.close();
      for (const client of open) client.destroy();
    },
  };
}
