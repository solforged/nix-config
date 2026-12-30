// Tells the terminal which command brings a session back after it restarts or reopens a
// closed tab (OSC 7577, which Tern supports). The terminal gives each shell a secret
// token and runs only commands signed with it, so the token must never enter a sandbox:
// whoever has it can choose what this machine runs next.

import { createHash } from "node:crypto";

const MAX_BYTES = 2048;
const QUIET_MS = 20;

const base64 = (text) => Buffer.from(text).toString("base64");

function sign(fields, token) {
  const now = Math.floor(Date.now() / 1000);
  const body = `pid=${process.pid}:time=${now}:${fields}`;
  const mac = createHash("sha256").update(`${body}:${token}`).digest("hex");
  return `\x1b]7577;${body}:mac=${mac}\x1b\\`;
}

export const forgetCommand = (token) => sign("clear=1", token);

// A command too long to report also withdraws the previous one, which may allow more.
export function resumeCommand(argv, cwd, token) {
  const report = sign(`argv=${argv.map(base64).join(",")}:cwd=${base64(cwd)}`, token);
  return Buffer.byteLength(report) > MAX_BYTES ? forgetCommand(token) : report;
}

// Passes a session's output through and adds sequences of our own once it pauses, so that
// they never land inside one of the session's.
export class SessionOutput {
  #stdout;
  #pending = "";
  #timer;

  constructor(stdout) {
    this.#stdout = stdout;
  }

  pass(chunk) {
    this.#stdout.write(chunk);
    if (this.#pending) this.#wait();
  }

  // Replaces a sequence still waiting: only the latest one counts.
  insert(sequence) {
    this.#pending = sequence;
    this.#wait();
  }

  flush() {
    clearTimeout(this.#timer);
    this.#stdout.write(this.#pending);
    this.#pending = "";
  }

  #wait() {
    clearTimeout(this.#timer);
    this.#timer = setTimeout(() => this.flush(), QUIET_MS);
  }
}
