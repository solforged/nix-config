#!/usr/bin/env node
// Guest CLI for requesting Bulla-attested host Nix actions from inside a
// temenos session. Obtains a session-bound single-use challenge nonce from
// temenos-daemon, requests WebAuthn passkey attestation via Bulla's sandbox
// bridge, and streams host command output back over ctrl.sock.

import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import net from "node:net";
import { dirname, join, resolve } from "node:path";

const ALLOWED_FLAGS = {
  "nix-check": ["--no-build"],
  "nix-build": [],
  "nix-switch": ["--dry"],
};

const USAGE = `Usage: temenos-host <nix-check [--no-build] | nix-build | nix-switch [--dry]> [--repo <dir>] [--summary <text>]`;

function findFlakeRoot(startDir) {
  for (let cur = resolve(startDir); ; cur = dirname(cur)) {
    if (existsSync(join(cur, "flake.nix"))) return cur;
    if (dirname(cur) === cur) return resolve(startDir);
  }
}

export function parseHostActionCli(argv, cwd = process.cwd()) {
  if (argv.length === 0 || argv.includes("-h") || argv.includes("--help")) return { help: true };
  const action = argv[0];
  const allowedFlags = ALLOWED_FLAGS[action];
  if (!allowedFlags) {
    throw new Error(`unsupported action "${action}" (expected ${Object.keys(ALLOWED_FLAGS).join(", ")})`);
  }
  const args = [];
  let repo = "";
  let summary = "";
  for (let i = 1; i < argv.length; i++) {
    const tok = argv[i];
    if (tok === "--repo" || tok.startsWith("--repo=")) {
      repo = tok === "--repo" ? argv[++i] || "" : tok.slice("--repo=".length);
      if (!repo) throw new Error("--repo requires a directory");
    } else if (tok === "--summary" || tok.startsWith("--summary=")) {
      summary = tok === "--summary" ? argv[++i] || "" : tok.slice("--summary=".length);
      if (!summary) throw new Error("--summary requires text");
    } else if (allowedFlags.includes(tok)) {
      if (!args.includes(tok)) args.push(tok);
    } else {
      throw new Error(`unsupported option "${tok}" for ${action}`);
    }
  }
  const resolvedRepo = repo ? resolve(cwd, repo) : findFlakeRoot(cwd);
  if (!existsSync(join(resolvedRepo, "flake.nix"))) {
    throw new Error(`no flake.nix found in ${resolvedRepo}`);
  }
  return { help: false, action, args, repo: resolvedRepo, summary };
}

function requestBullaAttestation({ bullaBin, hubSocket, action, args, repo, nonce, summary }) {
  return new Promise((res, rej) => {
    const cliArgs = ["action", "--hub-socket", hubSocket, "--action", action, "--repo", repo, "--nonce", nonce];
    if (summary) cliArgs.push("--summary", summary);
    for (const a of args) cliArgs.push("--arg", a);
    const child = spawn(bullaBin, cliArgs, { stdio: ["inherit", "pipe", "inherit"] });
    let stdout = "";
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (c) => {
      stdout += c;
    });
    child.on("error", rej);
    child.on("close", (code, signal) => {
      if (code !== 0) return rej(new Error(`bulla action failed (${signal || `exit ${code}`})`));
      try {
        const parsed = JSON.parse(stdout.trim());
        if (!parsed.attestation || !parsed.sig_blob) return rej(new Error("bulla action returned incomplete attestation"));
        res(parsed);
      } catch (err) {
        rej(new Error(`failed to parse bulla action output: ${err.message}`));
      }
    });
  });
}

function ctlStream(sockPath, payload, onMessage) {
  return new Promise((res, rej) => {
    const conn = net.createConnection(sockPath);
    let buf = "";
    let done = false;
    const finish = (val, err) => {
      if (done) return;
      done = true;
      process.off("SIGINT", cancel);
      process.off("SIGTERM", cancel);
      if (err) rej(err);
      else res(val);
    };
    const cancel = () => {
      conn.destroy();
      finish(130);
    };
    process.on("SIGINT", cancel);
    process.on("SIGTERM", cancel);
    conn.setEncoding("utf8");
    conn.on("error", (err) => finish(undefined, err));
    conn.on("connect", () => conn.write(`${JSON.stringify(payload)}\n`));
    conn.on("data", (chunk) => {
      buf += chunk;
      for (let idx = buf.indexOf("\n"); idx !== -1; idx = buf.indexOf("\n")) {
        const line = buf.slice(0, idx).trim();
        buf = buf.slice(idx + 1);
        if (!line) continue;
        try {
          onMessage(JSON.parse(line), conn, finish);
        } catch (err) {
          conn.destroy();
          finish(undefined, err);
        }
      }
    });
    conn.on("close", () => finish(undefined, new Error("connection closed unexpectedly")));
  });
}

async function main() {
  const parsed = parseHostActionCli(process.argv.slice(2));
  if (parsed.help) {
    console.log(USAGE);
    return;
  }
  const ctlSock = process.env.TEMENOS_CTL_SOCK || "/run/box/ctrl.sock";
  const hubSocket = process.env.BULLA_HUB_SOCKET || "/run/box/bulla.sock";
  const bullaBin = process.env.TEMENOS_BULLA_BIN || "bulla";

  const challenge = await ctlStream(ctlSock, { op: "action-challenge" }, (msg, conn, finish) => {
    conn.end();
    if (!msg.ok || !msg.nonce) finish(undefined, new Error(msg.error || "could not obtain action challenge from host"));
    else finish(msg);
  });

  const signed = await requestBullaAttestation({
    bullaBin,
    hubSocket,
    action: parsed.action,
    args: parsed.args,
    repo: parsed.repo,
    nonce: challenge.nonce,
    summary: parsed.summary,
  });

  process.exitCode = await ctlStream(
    ctlSock,
    { op: "run-action", attestation: signed.attestation, signature: signed.sig_blob },
    (msg, _conn, finish) => {
      if (msg.event === "stdout" && typeof msg.data === "string") process.stdout.write(msg.data);
      else if (msg.event === "stderr" && typeof msg.data === "string") process.stderr.write(msg.data);
      else if (msg.event === "exit") {
        if (msg.error) console.error(`temenos-host: ${msg.error}`);
        finish(typeof msg.code === "number" ? msg.code : msg.ok ? 0 : 1);
      } else if (msg.ok === false) {
        finish(undefined, new Error(msg.error || "host rejected action"));
      }
    },
  );
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main().catch((err) => {
    console.error(`temenos-host: ${err.message}`);
    process.exit(1);
  });
}
