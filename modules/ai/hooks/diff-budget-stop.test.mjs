import assert from "node:assert/strict";
import test from "node:test";
import { parseHarness, summarize } from "./diff-budget-stop.mjs";

test("parseHarness selects explicit harness or defaults to agy", () => {
  assert.equal(parseHarness(["--harness", "claude"]), "claude");
  assert.equal(parseHarness(["--harness", "agy"]), "agy");
  assert.equal(parseHarness([]), "agy");
});

test("summarize separates prod, test, docs, lockfiles, and renames", () => {
  const numstat = [
    "120\t10\tsrc/app.ts",
    "50\t0\tsrc/{old => new}/util.ts",
    "200\t5\tsrc/app.test.ts",
    "500\t0\tflake.lock",
    "300\t0\tdocs/guide.md",
    "-\t-\tassets/logo.png",
  ].join("\n");

  const { prod, test: tests, netProd } = summarize(numstat);
  assert.equal(netProd, 160);
  assert.deepEqual(prod.files, [
    { path: "src/app.ts", net: 110, churn: 130 },
    { path: "src/new/util.ts", net: 50, churn: 50 },
  ]);
  assert.deepEqual(tests, { add: 200, del: 5, files: 1 });
});
