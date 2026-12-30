import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";
import { forgetCommand, resumeCommand, SessionOutput } from "./resume.mjs";

const TOKEN = "t".repeat(43);

// What the terminal does with a report: check the signature, then read the fields.
function read(sequence) {
  const [, body, mac] = sequence.match(/^\x1b\]7577;(.*):mac=([0-9a-f]{64})\x1b\\$/);
  assert.equal(mac, createHash("sha256").update(`${body}:${TOKEN}`).digest("hex"));
  const fields = Object.fromEntries(body.split(":").map((field) => field.split(/=(.*)/s, 2)));
  const text = (value) => Buffer.from(value, "base64").toString();
  return { cleared: fields.clear === "1", argv: fields.argv?.split(",").map(text), cwd: fields.cwd && text(fields.cwd) };
}

test("reports a signed command, with arguments and directory intact", () => {
  const argv = ["temenos", "omp", "--add=/Users/me/src/a b:ro", "--net=allow:a.com,b.com"];
  assert.deepEqual(read(resumeCommand(argv, "/Users/me/src/été", TOKEN)), {
    cleared: false,
    argv,
    cwd: "/Users/me/src/été",
  });
});

test("a command too long to report withdraws the previous one", () => {
  assert.equal(read(resumeCommand(["temenos", "x".repeat(2048)], "/", TOKEN)).cleared, true);
  assert.equal(read(forgetCommand(TOKEN)).cleared, true);
});

test("waits for a pause in the output, and then sends only the latest report", (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const written = [];
  const output = new SessionOutput({ write: (chunk) => written.push(chunk) });
  output.insert("old");
  output.pass("\x1b[3");
  t.mock.timers.tick(15);
  output.pass("1m");
  output.insert("new");
  t.mock.timers.tick(15);
  output.pass("text");
  t.mock.timers.tick(100);
  assert.equal(written.join("|"), "\x1b[3|1m|text|new");
});
