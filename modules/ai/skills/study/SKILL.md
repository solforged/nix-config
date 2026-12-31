---
name: study
description: "Guides interactive study of concepts, readings, or code, drafting standalone OKF v0.3 wiki pages and atomic nota flash cards."
disable-model-invocation: true
argument-hint: "[topic, file, module, or commit]"
---

# Interactive study and wiki capture

Guide interactive learning across both conceptual topics (philosophy, philology, history, theory, or personal reading) and existing codebases, turning durable takeaways into standalone OKF v0.3 wiki drafts and atomic `nota` flash cards.

## Session setup

1. Inspect the argument and the current conversation.
   - If invoked with a file, directory, commit diff, symbol, or repository roadmap target, enter **code reconstruction mode**.
   - If invoked with a concept, term, work, person, or domain question, enter **conceptual study mode**.
   - If invoked mid-thread with no argument (or matching the active discussion), synthesize what was already covered in this session under the appropriate mode and continue.
   - If invoked at the start of a fresh session with no argument, run `nota` and `nota card status`, read `$MEMORY_DIR/now.md` and `$MEMORY_DIR/index.md` (default `~/wiki`), and propose 2-3 code or conceptual topics worth studying now.

## Conceptual study mode

1. Read `$MEMORY_DIR/index.md` and run `nota find --notes <topic>` (or `nota graph maps`) before teaching so you build on existing wiki notes and avoid duplicates.
2. Teach with a clear direct explanation first: core intuition, etymology or original terms when relevant (such as Greek or Latin forms), contrasts with neighboring ideas, concrete examples, and primary-source anchors. Include a brief comprehension check when helpful, and shift to Socratic probing if the user is reviewing familiar material or asks to be quizzed.
3. Draft live in `$MEMORY_DIR` with a clear review-from-scratch structure:
   - After the first substantive exchange, write a standalone `status: draft` page. If the prompt looks like a quick single-turn lookup, confirm briefly before creating a new page.
   - Update and enrich that same draft in place as follow-up turns add distinctions, sources, examples, or open questions.
   - Keep one atomic note per distinct claim, debate, concept, or reference anchor inside flat `notes/`, named with `nota id --slug <short-slug>` (`notes/YYYYMMDDTHHMMSS--<slug>.md`) and classified via orthogonal `type:` (`claim`, `debate`, `reference`, `map`, `concept`, `investigation`, `project`, `entity`) plus 2–5 lowercase kebab-case `tags:`. Split out a linked claim or debate note whenever a distinct thread or competing perspective emerges.
   - Organize each page so it can be read cold months later. Cover core definition and intuition, original terms or etymology when relevant, distinctions against neighboring concepts, concrete examples or primary-source anchors, and open questions from the session.
4. Keep strict OKF v0.3 frontmatter, epistemic hygiene, and sync safety:
   - Include YAML 1.2 frontmatter with `title` (matching `# ` heading), `type`, `status: draft`, `tags` (lowercase kebab-case, never duplicating `type`), `description`, `sources`, `updated_at` (RFC 3339), and `generated` (`by: agent/study` and RFC 3339 `at`).
   - Use American spelling, sentence-cased titles and headings, Oxford commas, plain prose, and standard relative Markdown links (never wikilinks).
   - Cite primary texts, passage numbers, historical dates, and classical or foreign-language quotes cleanly when verified via local files or web search. Mark any model-memory citation or detail `[unverified]` inline so `/tend` verifies it before promotion.
   - Never edit a `status: stable` page directly. When new material bears on a `status: stable` page, prepend a concise suggested-update bullet under `## YYYY-MM-DD` in `log.md` instead, and leave promotion (`status: stable`, `verified: [{ by: "human:sol", at: ... }]`) to `/tend`.
   - Record created or substantially updated drafts via `nota log "Studied <topic>; drafted <rel-path>" --tag study --see <rel-path>` and validate with `nota check`.
   - Do not hand-edit `index.md`, `glossary.md`, or `daily/`, and do not run `nota render` during `/study`; `amarna`'s single-writer timer updates those rendered views.
5. Offer opt-in flash cards at natural wrap-up (or whenever asked):
   - Run `nota card status` and `nota card list --all --deck <deck>` to reuse existing decks and avoid duplicate cards.
   - Propose 2-4 atomic candidate cards covering the key definitions, distinctions, or etymologies, setting `--from <relative-wiki-path>` so each card links back to its page. Run `nota card add` only for cards the user approves.

## Code reconstruction mode

1. Read the target code first and select 4-6 self-contained focal chunks (5-25 lines each) that carry the core idioms, control flow, types, or invariants.
2. State the session plan in 2-3 lines (target, chunk count, and card deck) and ask the first question immediately.
3. Step through one focal chunk at a time:
   - Show the exact snippet with its `file:lines` citation.
   - Ask one concrete question at a time, rotating across predict, trace, invariant/why, review/bug-hunt, and contrast styles.
   - Wait for the user's answer before revealing the full explanation.
   - Respond concisely. If the reasoning holds, confirm it (adding at most one nuance) and move on. Otherwise give a 2-4 sentence mental model anchored in the exact lines, ask one short verification follow-up if needed, and note the gap for cards.
   - Offer a natural wrap-up after 4-6 chunks or whenever the user says "wrap up" or "make cards".
4. At wrap-up, turn gaps into atomic flash cards:
   - Run `nota card status` and `nota card list --all --deck <deck>` to avoid duplicates.
   - Draft and add 5-10 atomic cards focused on the idioms, syntax traps, and invariants that caused hesitation or matter most when reviewing future diffs. Put a short real snippet (3-10 lines) in `--prompt`, keep `--answer` to 1-3 crisp sentences, put extra nuance in `--notes`, and point `--from` at `path:start-end`. Quote snippets so the shell leaves `$` and backticks intact.
   - Draft a wiki page in `notes/` during code mode only when a durable cross-project concept or investigation warrants one (or when asked). If a follow-up study item emerged, offer to add a `- [ ] NEXT ...` task to the relevant `type: investigation` page in `$MEMORY_DIR/notes/`.

## Wrap-up

Close either mode with 3-5 brief bullets summarizing what clicked, which draft pages or cards were created, and a good next step.
