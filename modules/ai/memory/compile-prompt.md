<!-- nota-compile -->

# Wiki compile pass

Compile the uncompiled `nota log` entries and scrubbed session digests below into the personal Open Knowledge Format (OKF) v0.3 wiki in the current working directory.

## Inspect first

Read `index.md`, `user.md`, `now.md`, `log.md`, and run `nota graph maps` / `nota find --notes <topic>` for topics in the material below. Deduplicate against existing pages and prior `log.md` notes so settled facts are never repeated unless new synthesis, decisions, or open questions emerged.

## Signal bar and routing

Skip routine debugging noise, trivial lookups, and formatting chatter. Never copy secrets, tokens, or credentials into the wiki.

Capture substantive non-work discussions (reading, philology, history, philosophy, personal research, health, or finances) and durable cross-project engineering decisions, trade-offs, or investigations:

- Store all durable pages flat inside `notes/` with immutable UTC Denote filenames minted via `nota id --slug <short-slug>` (`notes/YYYYMMDDTHHMMSS--short-slug.md`), rather than routing across legacy category folders.
- Choose the appropriate orthogonal `type:` frontmatter value:
  - `project` for systems, repositories, and builds owned by the user.
  - `investigation` for open-ended research questions and multi-session comparisons.
  - `map` for curated entry points, outlines, and research trails.
  - `claim` for atomic propositional notes arguing or explaining one concrete claim or mechanism.
  - `debate` for cross-examination notes contrasting competing perspectives on shared evidence.
  - `reference` for reusable factual anchors (tables, chronologies, philology glossaries, cheatsheets).
  - `concept` for standalone explanatory monographs.
- Add 2–5 flat lowercase kebab-case YAML `tags:` per note (never duplicating canonical `type:` names). Link new notes into an existing Cluster Map when one fits, create a new `status: draft` Cluster Map with `parent:` pointing to an existing top-level Domain Map when a sub-topic accumulates multiple notes (reviewed during `/tend`), or leave standalone drafts unmapped for `/tend`.
- Create or update a `status: draft` page when a topic has enough standalone synthesis to revisit later.
- For brief unlisted local proper nouns (hosts, repos, or tools) that do not yet warrant a page, run `nota name <name> --is "<one-line definition>"`.

## Write rules

- Never overwrite a `status: stable` page. When new material bears on a `status: stable` page, prepend a concise suggested-update bullet under `## YYYY-MM-DD` in `log.md` instead.
- Preserve prose in `status: draft` pages with `generated.by: agent/study`. Do not rewrite or duplicate their explanations; only add relative cross-links or append new synthesis if later sessions revisit the topic.
- Never edit `## Snapshot` or `## Working style` in `user.md`. Only add durable interests under `## Interests` when clearly warranted.
- Refresh `now.md` directly when active focus or open threads changed, keeping it concise for thin session startup.
- Include YAML 1.2 frontmatter on every page in `notes/` with `title` (matching the `# ` heading), `type`, `status: draft`, `tags` (lowercase kebab-case), `description`, `sources`, `updated_at` (RFC 3339), and `generated` (`by: agent/compile` and RFC 3339 `at`), plus `stale_after` when time-sensitive.
- Use American spelling, sentence-cased titles and headings, Oxford commas, plain prose, and standard relative Markdown links. Never use wikilinks.
- Do not hand-edit `index.md`, `glossary.md`, or `daily/` logs; `nota render` updates those deterministically after this pass.
- Prepend a concise `- [compile] ...` summary under `## YYYY-MM-DD` in `log.md` whenever you create or update pages.

## Verification

Run `nota render && nota check` and fix every structural error before finishing.
