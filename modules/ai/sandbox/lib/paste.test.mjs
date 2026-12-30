import assert from "node:assert/strict";
import test from "node:test";
import { escapePath, PasteFilter, pastedPaths } from "./paste.mjs";

const b64 = (text) => Buffer.from(text).toString("base64");
const osc = (body, end = "\x07") => `\x1b]5522;type=read:${body}${end}`;
const listing = (types) =>
  osc("status=OK:pw=cHc=", "\x1b\\") +
  osc(`status=DATA:mime=${b64(".")}:pw=cHc=;${b64(types)}`, "\x1b\\") +
  osc("status=DONE:pw=cHc=", "\x1b\\");
const reply = (mime, ...chunks) =>
  osc("status=OK") + chunks.map((c) => osc(`status=DATA:mime=${b64(mime)};${b64(c)}`)).join("") + osc("status=DONE");

function run(input, { translate = () => null, size = Infinity } = {}) {
  const filter = new PasteFilter(translate);
  const bytes = Buffer.from(input);
  const out = [];
  for (let at = 0; at < bytes.length; at += size) out.push(filter.push(bytes.subarray(at, at + size)));
  out.push(filter.flush());
  return Buffer.concat(out).toString();
}

const exists = (...paths) => (path) => paths.includes(path);

test("a paste made only of existing absolute paths is read as those paths", () => {
  const screenshot = "/t/Screenshot at 4.51.00\u202fPM.png";
  const known = exists("/t/a b.txt", "/t/c.csv", "/t/it's.txt", screenshot);
  for (const [text, paths] of [
    ["/t/a\\ b.txt /t/c.csv", ["/t/a b.txt", "/t/c.csv"]],
    ["'/t/a b.txt' ", ["/t/a b.txt"]],
    ["'/t/it'\\''s.txt'", ["/t/it's.txt"]],
    ["/t/it's.txt", ["/t/it's.txt"]],
    ["/t/a b.txt", ["/t/a b.txt"]],
    ["file:///t/a%20b.txt", ["/t/a b.txt"]],
    [escapePath(screenshot), [screenshot]],
    ["see /t/c.csv", null],
    ["/t/c.csv is wrong", null],
    ["/t/missing.txt", null],
    ["c.csv", null],
    ["", null],
  ]) {
    assert.deepEqual(pastedPaths(text, known), paths, text);
  }
});

test("both paste encodings deliver the translated text, however the input is split", () => {
  const seen = [];
  const translate = (text, { files }) => {
    seen.push([text, files]);
    return text.replace("/host/", "/in/");
  };
  const long = `/host/${"é".repeat(5000)}`;
  const input = `a\x1b[200~'/host/x y' \x1b[201~b${listing("text/plain")}${reply("text/plain", "/host/", "one")}${listing(
    "text/plain text/uri-list\n",
  )}${reply("text/plain", long)}\x1b[A`;
  const whole = run(input, { translate });
  assert.deepEqual(seen, [
    ["'/host/x y' ", false],
    ["/host/one", false],
    [long, true],
  ]);
  assert.ok(whole.startsWith("a\x1b[200~'/in/x y' \x1b[201~b"));
  assert.ok(whole.includes(reply("text/plain", "/in/one")));
  assert.ok(whole.endsWith("\x1b[A"));
  const sent = [...whole.matchAll(/mime=dGV4dC9wbGFpbg==;([^\x07]*)/g)].slice(1).map((m) => Buffer.from(m[1], "base64"));
  assert.ok(sent.length > 1 && sent.every((chunk) => chunk.length <= 4096));
  assert.equal(Buffer.concat(sent).toString(), long.replace("/host/", "/in/"));
  for (const size of [1, 7, 1024]) assert.equal(run(input, { translate, size }), whole);
});

test("keys, images, refusals, and untranslated or oversized pastes pass through byte for byte", () => {
  const huge = "/x ".repeat(200_000);
  for (const input of [
    "\x1b",
    "\x1b[A\x1bOP\x1b]11;rgb:0/0/0\x07",
    "\x1b[200~plain\x1b[201~",
    listing("image/png") + reply("image/png", "\x89PNG\x00\x1b[200~"),
    listing("text/plain") + reply("text/plain", "hello"),
    osc(`status=DATA:mime=${b64("text/plain")};${b64("/x")}`) + osc("status=EPERM"),
  ]) {
    for (const size of [1, Infinity]) assert.equal(run(input, { size }), input);
  }
  const never = () => assert.fail("an oversized paste is not translated");
  const chunks = huge.match(/.{1,4096}/gs);
  for (const input of [`\x1b[200~${huge}\x1b[201~`, reply("text/plain", ...chunks)]) {
    assert.equal(run(input, { translate: never, size: 1024 }), input);
  }
});

test("a lone Escape is held only until the caller flushes it", () => {
  const filter = new PasteFilter(() => null);
  assert.equal(filter.push(Buffer.from("\x1b")).length, 0);
  assert.ok(filter.undecided);
  assert.equal(filter.flush().toString(), "\x1b");
  filter.push(Buffer.from("\x1b[200~half a paste"));
  assert.ok(!filter.undecided);
});
