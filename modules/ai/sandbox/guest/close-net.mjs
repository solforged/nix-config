#!/usr/bin/env node
// Narrows this session's network to the given policy, and fails unless the host says it did.
// A blind session runs it between loading its dev shell and starting the agent.

import net from "node:net";

const conn = net.createConnection("/run/box/ctrl.sock");
let reply = "";
conn.setEncoding("utf8");
conn.setTimeout(10_000, () => conn.destroy());
conn.on("error", () => {});
conn.on("close", () => process.exit(1));
conn.on("data", (chunk) => {
  reply += chunk;
  if (reply.includes("\n")) process.exit(JSON.parse(reply).ok ? 0 : 1);
});
conn.write(`${JSON.stringify({ op: "set-net", net: process.argv[2] })}\n`);
