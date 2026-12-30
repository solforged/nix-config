#!/usr/bin/env node
// Runs inside a session's namespace, beside omp. Tells the host which ports the session
// listens on, and carries the connections its browser makes to them. The host decides
// which ports it shares, and on which port of its own; anything in the session can ask for
// that by connecting to PORTS_SOCK, which answers for the servers running at that moment.

import { readFileSync, rmSync } from "node:fs";
import net from "node:net";

const CTL_SOCK = process.env.TEMENOS_CTL_SOCK;
const PORTS_SOCK = process.env.TEMENOS_PORTS_SOCK;
const SERVICES = (() => {
  try {
    const parsed = JSON.parse(process.env.TEMENOS_SERVICES || "[]");
    return Array.isArray(parsed) ? parsed : [];
  } catch {
    return [];
  }
})();
const SERVICE_PORTS = new Set(SERVICES.map((s) => Number(s.localPort || s.port)).filter(Boolean));
const LISTEN = "0A";
// Listening addresses as /proc spells them, and where to reach each.
const TABLES = {
  "/proc/net/tcp": { "0100007F": "127.0.0.1", "00000000": "127.0.0.1" },
  "/proc/net/tcp6": {
    "00000000000000000000000001000000": "::1",
    "00000000000000000000000000000000": "::1",
    "0000000000000000FFFF00000100007F": "127.0.0.1",
  },
};

let host = null;
let ports = new Map();
let reported = "";
let answered = true;
let shared = {};
const questions = new Set();

function listeningPorts() {
  const found = new Map();
  for (const [file, hosts] of Object.entries(TABLES)) {
    for (const line of readFileSync(file, "latin1").split("\n").slice(1)) {
      const [, local, , state] = line.trim().split(/\s+/);
      if (state !== LISTEN) continue;
      const [address, port] = local.split(":");
      const target = hosts[address];
      const portNum = parseInt(port, 16);
      if (target && !SERVICE_PORTS.has(portNum) && !found.has(portNum)) found.set(portNum, target);
    }
  }
  return found;
}

function report() {
  if (!host) return;
  ports = listeningPorts();
  const message = JSON.stringify({ op: "ports", ports: [...ports.keys()].sort((a, b) => a - b) });
  if (message === reported) return;
  host.write(`${message}\n`);
  reported = message;
  answered = false;
}

function answerQuestions() {
  for (const question of questions) question.end(JSON.stringify(shared));
  questions.clear();
}

// Connects two sockets. When one closes after finishing, the other still delivers what it
// holds; stream.pipeline() would drop that. lib/ports.mjs has the same function.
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

function carry(conn, target) {
  const browser = net.createConnection(CTL_SOCK);
  const server = net.createConnection(target);
  browser.write(`${JSON.stringify({ op: "accept", conn })}\n`);
  join(browser, server);
}

function connect() {
  const conn = net.createConnection(CTL_SOCK);
  let buf = "";
  conn.setEncoding("utf8");
  conn.on("connect", () => {
    host = conn;
    reported = "";
    report();
  });
  conn.on("data", (chunk) => {
    buf += chunk;
    for (let idx = buf.indexOf("\n"); idx !== -1; idx = buf.indexOf("\n")) {
      const msg = JSON.parse(buf.slice(0, idx));
      buf = buf.slice(idx + 1);
      if (msg.event === "ports") {
        shared = msg.ports;
        answered = true;
        answerQuestions();
      } else if (msg.event === "connect") {
        carry(msg.conn, { host: ports.get(msg.port), port: msg.port });
      }
    }
  });
  conn.on("error", () => {});
  // The host daemon restarts with updates.
  conn.on("close", () => {
    host = null;
    shared = {};
    answered = true;
    answerQuestions();
    setTimeout(connect, 1000);
  });
}

function startServiceForwarders() {
  for (const svc of SERVICES) {
    const localPort = Number(svc.localPort || svc.port);
    const server = net.createServer({ pauseOnConnect: true }, (client) => {
      client.on("error", () => {});
      const tunnel = net.createConnection(CTL_SOCK);
      let buf = Buffer.alloc(0);
      tunnel.on("error", () => client.destroy());
      tunnel.on("connect", () => {
        tunnel.write(`${JSON.stringify({ op: "dial-service", host: svc.host, port: svc.port })}\n`);
      });
      const onReply = (chunk) => {
        buf = Buffer.concat([buf, chunk]);
        const idx = buf.indexOf(0x0a);
        if (idx === -1) return;
        tunnel.off("data", onReply);
        let reply;
        try {
          reply = JSON.parse(buf.subarray(0, idx).toString("utf8"));
        } catch {
          client.destroy();
          tunnel.destroy();
          return;
        }
        if (!reply?.ok) {
          client.destroy();
          tunnel.destroy();
          return;
        }
        const rest = buf.subarray(idx + 1);
        if (rest.length > 0) client.write(rest);
        client.resume();
        join(client, tunnel);
      };
      tunnel.on("data", onReply);
    });
    server.on("error", () => {});
    server.listen({ host: "127.0.0.1", port: localPort });
  }
}

rmSync(PORTS_SOCK, { force: true });
startServiceForwarders();
net
  .createServer((question) => {
    question.on("error", () => {});
    question.on("close", () => questions.delete(question));
    questions.add(question);
    report();
    if (answered) answerQuestions();
  })
  .listen(PORTS_SOCK);
connect();
setInterval(report, 250);
