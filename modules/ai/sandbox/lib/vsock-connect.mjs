#!/usr/bin/env node
// Bidirectional host -> guest Cloud Hypervisor vsock bridge for SSH ProxyCommand.
// Connects to the Cloud Hypervisor vsock Unix socket, performs the
// `CONNECT <port>\n` -> `OK <host_port>\n` handshake, and pipes stdio raw.

import net from "node:net";

const [sockPath, portStr] = process.argv.slice(2);
const port = Number(portStr);
if (!sockPath || !Number.isInteger(port) || port < 1) {
  console.error("usage: temenos-vsock-connect <vsock-unix-path> <port>");
  process.exit(2);
}

const conn = net.createConnection(sockPath);
let buf = Buffer.alloc(0);
let connected = false;

conn.on("connect", () => {
  conn.write(`CONNECT ${port}\n`);
});

conn.on("data", (chunk) => {
  if (connected) {
    process.stdout.write(chunk);
    return;
  }
  buf = Buffer.concat([buf, chunk]);
  const nl = buf.indexOf(0x0a);
  if (nl === -1) return;
  const line = buf.subarray(0, nl).toString("utf8").trim();
  const rest = buf.subarray(nl + 1);
  if (!line.startsWith("OK ")) {
    console.error(`temenos-vsock-connect: handshake failed: ${line}`);
    conn.destroy();
    process.exit(1);
  }
  connected = true;
  if (rest.length > 0) process.stdout.write(rest);
  process.stdin.pipe(conn);
});

conn.on("error", (err) => {
  console.error(`temenos-vsock-connect: ${err.message}`);
  process.exit(1);
});

conn.on("end", () => process.exit(0));
process.stdin.on("end", () => conn.end());
