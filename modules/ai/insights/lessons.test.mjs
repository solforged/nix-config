import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import test from "node:test";
import { FACET_SCHEMA_VERSION, recordDecision, verifyQuotes } from "./extract.mjs";
import { LIMITS, archiveByName, lintLesson, readLessons, restoreByName, runLessons } from "./lessons.mjs";

const DAY = 86_400_000;
const START = Date.parse("2026-12-01T12:00:00Z");
const at = (days) => new Date(START + days * DAY).toISOString();
const NOTHING = { repeats: [], lessons: [], suggestions: [] };

function write(file, content) {
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, content);
}

// A throwaway home with a scripted writer; `reply` sees the findings and returns the writer's output.
function setup(t) {
  const homeDir = mkdtempSync(join(tmpdir(), "lessons-"));
  t.after(() => rmSync(homeDir, { recursive: true, force: true }));
  const stateDir = join(homeDir, "state");
  const agent = join(homeDir, ".omp", "agent");
  return {
    homeDir,
    stateDir,
    rule: (name) => join(agent, "rules", `${name}.md`),
    skill: (name) => join(agent, "managed-skills", name, "SKILL.md"),
    notice: () => readFileSync(join(agent, "lessons-notice.txt"), "utf8").trim(),
    lesson: (name) => readLessons(stateDir).lessons[name],
    facet(id, day, facet, { harness = "omp", project = "demo" } = {}) {
      write(
        join(stateDir, "facets", `${harness}-${id}.json`),
        JSON.stringify({
          schemaVersion: FACET_SCHEMA_VERSION,
          extractedAt: at(day),
          harness,
          sessionId: id,
          project,
          startedAt: at(day),
          endedAt: at(day),
          mtimeMs: START + day * DAY,
          request: `request ${id}`,
          facet: { summary: `summary ${id}`, corrections: [], ...facet },
        }),
      );
    },
    // An omp transcript whose bash calls are [command, failed] pairs.
    session(id, day, calls, extra = []) {
      const events = calls.flatMap(([command, isError], i) => [
        { type: "message", timestamp: at(day), message: { role: "assistant", content: [{ type: "toolCall", id: `c${i}`, name: "bash", arguments: { command } }] } },
        { type: "message", timestamp: at(day), message: { role: "toolResult", toolCallId: `c${i}`, toolName: "bash", isError, content: [{ type: "text", text: "out" }] } },
      ]);
      const lines = [{ type: "session", id, cwd: "/home/u/src/demo", timestamp: at(day) }, ...events, ...extra];
      write(join(agent, "sessions", "demo", `${id}.jsonl`), lines.map((l) => JSON.stringify(l)).join("\n"));
    },
    async run(day, reply = () => NOTHING, options = {}) {
      let asked = 0;
      const result = await runLessons({
        homeDir,
        stateDir,
        model: "writer",
        checkModel: "small",
        nowMs: START + day * DAY + 1000,
        run: async ({ prompt, model }) => {
          if (model === "small") return options.loading(JSON.parse(prompt.match(/<tasks>\n([\s\S]*)\n<\/tasks>/)[1]));
          asked++;
          const rejected = prompt.match(/<rejected>\n([\s\S]*)\n<\/rejected>/);
          if (rejected) return { lessons: options.retry?.(JSON.parse(rejected[1])) ?? [] };
          const findings = prompt.match(/<findings>\n([\s\S]*)\n<\/findings>/)[1].split("\n").map((l) => JSON.parse(l));
          return { ...NOTHING, ...reply(findings) };
        },
        ...options,
      });
      return { ...result, asked };
    },
  };
}

const mistake = { rule_candidates: [{ slug: "x", tool: "bash", symptom: "frob --old fails.", fix: "Use --new." }] };
const correction = (quote) => ({ corrections: [{ detail: "Prefers frob --new.", quote, lasting: true }] });
const ids = (findings) => findings.map((f) => f.id);
const rule = (findings, extra = {}) => ({
  action: "create",
  kind: "rule",
  name: "frob-new-flag",
  project: "",
  problem: "frob --old no longer works.",
  description: "Use frob --new instead of --old",
  body: "Run `frob --new`.",
  condition: ["frob --old"],
  scope: ["tool:bash"],
  findings: ids(findings),
  ...extra,
});
const skill = (findings, extra = {}) =>
  rule(findings, {
    kind: "skill",
    name: "ship-demo",
    description: "Ships the demo when a release is requested.",
    condition: [],
    scope: [],
    ...extra,
  });

async function withTrialRule(t) {
  const h = setup(t);
  for (const id of ["a", "b"]) {
    h.facet(id, 0, mistake);
    h.session(id, 0, [["frob --old x", true]]);
  }
  await h.run(0, (f) => ({ lessons: [rule(f)] }));
  assert.equal(h.lesson("frob-new-flag").status, "trial");
  return h;
}

test("a problem needs two sessions, unless the user corrected it in their own words", async (t) => {
  const h = setup(t);
  h.facet("a", 0, mistake);
  h.session("a", 0, [["frob --old x", true]]);
  assert.equal((await h.run(0, (f) => ({ lessons: [rule(f)] }))).asked, 0);

  h.facet("b", 1, { corrections: [{ detail: "Unverified.", quote: "", lasting: true }] });
  const alone = await h.run(1, (f) => ({ lessons: [rule(f.filter((x) => x.session === "omp:b"))] }));
  assert.deepEqual(alone.rejected, [{ name: "frob-new-flag", reasons: ["not enough evidence"] }]);

  h.facet("c", 2, correction("always use the new flag"));
  h.session("c", 2, [["frob --old y", true]]);
  await h.run(2, (f) => ({ lessons: [rule(f.filter((x) => x.quote))] }));
  assert.match(readFileSync(h.rule("frob-new-flag"), "utf8"), /condition:\n {2}- "frob --old"\nscope:\n {2}- "tool:bash"\ninterruptMode: never/);
  assert.equal(h.notice(), "Lessons: added rule frob-new-flag.");
});

test("one-off corrections never reach the writer, and old findings alone don't wake it", async (t) => {
  const h = setup(t);
  h.facet("a", 0, { ...mistake, corrections: [{ detail: "Do music first.", quote: "do music first please", lasting: false }] });
  h.facet("b", 0, mistake);
  let seen;
  await h.run(0, (f) => {
    seen = f;
    return NOTHING;
  });
  assert.deepEqual(seen.map((f) => f.kind), ["tool mistake", "tool mistake"]);
  assert.equal((await h.run(1)).asked, 0);
});

test("quotes count only when the user typed them", () => {
  const record = { turns: [{ role: "user", text: "Please ALWAYS run the\nlinter first." }, { role: "assistant", text: "I will skip the tests" }] };
  const quotes = ["always run the linter", "skip the tests", "the linter", "ways run the linter"];
  const kept = (templates) => verifyQuotes(quotes.map((quote) => ({ quote })), record, templates).map((c) => c.quote);
  assert.deepEqual(kept(), ["always run the linter", "", "", ""]);
  assert.deepEqual(kept(["# Lint\n\nAlways run the linter first."]), ["", "", "", ""], "expanded command text");
});

test("a rejected rule gets one retry with the real calls, without credentials", async (t) => {
  const h = setup(t);
  const token = `ghp_${"a".repeat(28)}`;
  for (const id of ["a", "b"]) {
    h.facet(id, 0, mistake);
    // As many good calls as bad ones: a pattern matching both is no better than a coin flip.
    h.session(id, 0, [[`TOKEN=${token} frob --old x`, true], ["frob --new x", false]]);
  }
  const broad = (f) => ({ lessons: [rule(f, { condition: ["frob"] }), rule(f, { name: "hopeless", condition: ["nope"] })] });
  let shown;
  const res = await h.run(0, broad, {
    retry: (rejected) => {
      shown = rejected;
      const { name, description, body, scope } = rejected[0];
      return [
        { name, description, body, scope, condition: ["frob --old"] },
        { name: "hopeless", description, body, scope, condition: ["still nope"] },
      ];
    },
  });
  assert.equal(res.asked, 2);
  assert.deepEqual(res.changes.map((c) => c.name), ["frob-new-flag"]);
  assert.deepEqual(res.rejected.map((r) => r.name), ["hopeless"]);
  assert.equal(shown[1].failed_calls_not_matched[0].call, "TOKEN=[REDACTED_SECRET] frob --old x");
  assert.equal(shown[1].failed_calls_not_matched[0].error, "out");
});

test("a rule must match a call that failed and not mostly calls that worked", async (t) => {
  const h = setup(t);
  for (const id of ["a", "b"]) h.facet(id, 0, mistake);
  h.session("a", 0, [["frob --old x", true], ["frob --new x", false], ["frob --new y", false]]);
  const res = await h.run(0, (f) => ({
    lessons: [
      rule(f, { name: "too-broad", condition: ["frob --"] }),
      rule(f, { name: "misses", condition: ["frobnicate"] }),
      // Matches the plain command but not its JSON-escaped form.
      rule(f, { name: "anchored", condition: ["^frob --old"] }),
    ],
  }));
  assert.deepEqual(res.changes, []);
  assert.deepEqual(res.rejected.map((r) => [r.name, r.reasons[0]]), [
    ["too-broad", "matches 2 calls that worked and only 1 that failed"],
    ["misses", "matches none of the failed calls it was written for"],
    ["anchored", "matches none of the failed calls it was written for"],
  ]);
});

test("a skill must load for its own sessions and not for unrelated ones", async (t) => {
  const h = setup(t);
  for (const id of ["a", "b", "c", "d", "e"]) h.facet(id, 0, mistake);
  const propose = (f) => ({ lessons: [skill(f.filter((x) => ["omp:a", "omp:b"].includes(x.session)))] });
  const pick = (re) => ({ loading: (tasks) => ({ choices: tasks.filter((x) => re.test(x.text)).map((x) => ({ task: x.task, skills: ["land", "ship-demo"] })) }) });

  assert.match((await h.run(0, propose, { ...pick(/never/), dryRun: true })).rejected[0].reasons[0], /loads for 0 of the 2/);
  assert.match((await h.run(0, propose, { ...pick(/request/), dryRun: true })).rejected[0].reasons[0], /3 of 3 unrelated/);
  assert.ok(!existsSync(h.skill("ship-demo")));
  const inRepo = (f) => ({ lessons: [{ ...propose(f).lessons[0], project: "demo" }] });
  assert.equal((await h.run(0, inRepo, { ...pick(/request/), dryRun: true })).changes.length, 1, "same repo");
  await h.run(0, propose, pick(/request [ab]/));
  assert.match(readFileSync(h.skill("ship-demo"), "utf8"), /^---\nname: ship-demo\ndescription: "Ships/);
});

test("lint rejects what Anthropic's checklist and instructions-only lessons rule out", () => {
  assert.deepEqual(lintLesson(skill([])), []);
  assert.deepEqual(lintLesson(rule([])), []);
  for (const bad of [
    skill([], { name: "claude-helper" }),
    skill([], { name: "../escape" }),
    skill([], { description: "I can help when asked" }),
    skill([], { description: "Ships the demo" }),
    skill([], { body: "See [steps](steps.md)." }),
    skill([], { body: "#!/bin/sh\necho hi" }),
    skill([], { body: `Use ghp_${"a".repeat(28)}` }),
    rule([], { condition: ["("] }),
    rule([], { scope: ["text"] }),
  ]) {
    assert.equal(lintLesson(bad).length, 1, JSON.stringify(bad));
  }
});

test("at most three lessons are written a night, and at most twenty are on trial", async (t) => {
  const h = setup(t);
  let made = 0;
  for (let night = 0; made < LIMITS.onTrial; night++) {
    for (const id of ["a", "b"]) {
      h.facet(`${id}${night}`, night, mistake);
      h.session(`${id}${night}`, night, [["frob --old x", true]]);
    }
    const res = await h.run(night, (f) => ({ lessons: Array.from({ length: 5 }, (_, i) => rule(f, { name: `n${night}-${i}` })) }));
    assert.equal(res.changes.length, Math.min(3, LIMITS.onTrial - made));
    made += res.changes.length;
  }
  h.facet("z", 8, mistake);
  const full = await h.run(8, (f) => ({ lessons: [rule(f, { name: "one-more" })] }));
  assert.deepEqual(full.rejected[0].reasons, ["20 lessons are already on trial"]);
});

test("a lesson is archived after 30 unused days, counted from its last use", async (t) => {
  const h = await withTrialRule(t);
  h.session("c", 20, [], [{ type: "ttsr_injection", timestamp: at(20), injectedRules: ["frob-new-flag"] }]);
  await h.run(21);
  await h.run(49);
  assert.equal(h.lesson("frob-new-flag").status, "trial");
  await h.run(51);
  assert.equal(h.lesson("frob-new-flag").status, "archived");
  assert.ok(!existsSync(h.rule("frob-new-flag")));
  assert.equal(h.notice(), "Lessons: archived rule frob-new-flag (unused for 30 days).");
});

test("a repeated problem earns one revision, then the lesson is archived", async (t) => {
  const h = await withTrialRule(t);
  const repeat = (session, more = () => ({})) => (f) => {
    const hits = f.filter((x) => x.session === session);
    return { repeats: [{ lesson: "frob-new-flag", findings: ids(hits) }], ...more(hits) };
  };
  const revise = (hits) => ({ lessons: [rule(hits, { action: "revise", condition: ["frob +--old"] })] });

  h.facet("g", 2, mistake, { harness: "agy" });
  await h.run(2, repeat("agy:g", revise));
  assert.equal(h.lesson("frob-new-flag").fixes, 0, "other harnesses don't load lessons");

  h.facet("c", 3, mistake);
  await h.run(3, repeat("omp:c", revise));
  assert.equal(h.lesson("frob-new-flag").fixes, 1);
  assert.match(readFileSync(h.rule("frob-new-flag"), "utf8"), /frob \+--old/);

  h.facet("d", 4, mistake);
  const res = await h.run(4, repeat("omp:d"));
  assert.deepEqual(res.changes.map((c) => [c.verb, c.reason]), [["archived", "the problem kept happening after a revision"]]);
});

test("an edited lesson becomes the user's, and a deleted one is not recreated", async (t) => {
  const h = await withTrialRule(t);
  const edited = `${readFileSync(h.rule("frob-new-flag"), "utf8")}My note.\n`;
  writeFileSync(h.rule("frob-new-flag"), edited);
  await h.run(60);
  assert.equal(h.lesson("frob-new-flag").status, "yours");
  assert.equal(readFileSync(h.rule("frob-new-flag"), "utf8"), edited);

  const g = await withTrialRule(t);
  rmSync(g.rule("frob-new-flag"));
  g.facet("c", 1, mistake);
  const res = await g.run(1, (f) => ({ lessons: [rule(f)] }));
  assert.deepEqual(res.rejected[0].reasons, ["name is already taken"]);
  assert.ok(!existsSync(g.rule("frob-new-flag")));
});

test("a lesson never overwrites a file it didn't write", async (t) => {
  const h = setup(t);
  write(h.rule("frob-new-flag"), "mine");
  for (const id of ["a", "b"]) {
    h.facet(id, 0, mistake);
    h.session(id, 0, [["frob --old x", true]]);
  }
  const res = await h.run(0, (f) => ({ lessons: [rule(f)] }));
  assert.deepEqual(res.rejected[0].reasons, ["name is already taken"]);
  assert.equal(readFileSync(h.rule("frob-new-flag"), "utf8"), "mine");
});

test("archive and restore round-trip, and a restored lesson starts a fresh trial", async (t) => {
  const h = await withTrialRule(t);
  const target = { homeDir: h.homeDir, stateDir: h.stateDir, name: "frob-new-flag" };
  const before = readFileSync(h.rule("frob-new-flag"), "utf8");
  archiveByName({ ...target, nowMs: START + DAY });
  assert.ok(!existsSync(h.rule("frob-new-flag")));
  assert.throws(() => archiveByName(target), /no trial lesson/);

  restoreByName({ ...target, nowMs: START + 40 * DAY });
  assert.equal(readFileSync(h.rule("frob-new-flag"), "utf8"), before);
  await h.run(41);
  assert.equal(h.lesson("frob-new-flag").status, "trial");
  assert.throws(() => restoreByName(target), /no archived lesson/);
});

test("AGENTS.md lines are only suggested, and wait until answered", async (t) => {
  const h = setup(t);
  h.facet("a", 0, correction("always show me screenshots"));
  h.facet("b", 0, mistake);
  h.facet("c", 0, mistake);
  const suggest = (id, f) => ({ id, line: "Show screenshots first.", project: "", findings: ids(f) });
  const res = await h.run(0, (f) => ({
    suggestions: [suggest("show-screenshots", f), suggest("unquoted", f.filter((x) => !x.quote))],
  }));
  assert.deepEqual(res.rejected.map((r) => r.name), ["unquoted"]);
  assert.equal(h.notice(), "1 suggested AGENTS.md line needs your yes: /insights");
  assert.equal(readLessons(h.stateDir).waiting[0].quote, "always show me screenshots");
  recordDecision(h.stateDir, { id: "show-screenshots", status: "dismissed" });
  await h.run(1);
  assert.equal(h.notice(), "");
});

test("a failed run says so in the notice, and a dry run writes nothing", async (t) => {
  const h = setup(t);
  h.facet("a", 0, correction("always use the new flag"));
  h.session("a", 0, [["frob --old x", true]]);
  const dry = await h.run(0, (f) => ({ lessons: [rule(f)] }), { dryRun: true });
  assert.equal(dry.changes.length, 1);
  assert.ok(!existsSync(h.rule("frob-new-flag")));
  assert.ok(!existsSync(join(h.stateDir, "lessons.json")));
  await assert.rejects(h.run(0, () => { throw new Error("model unavailable"); }));
  assert.equal(h.notice(), "Lessons: last night's run failed: model unavailable");
  assert.equal(readLessons(h.stateDir).learnedAt, null);
});
