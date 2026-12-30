<!-- nota-compile -->

# Wiki compile pass

Compile the uncompiled `nota log` entries and scrubbed session digests below into the personal Open Knowledge Format (OKF) v0.3 wiki in the current working directory.

## Inspect first

Read `index.md`, `user.md`, `now.md`, `log.md`, and any existing pages related to topics in the material below. Deduplicate against existing pages and prior `log.md` notes so settled facts are never repeated unless new synthesis, decisions, or open questions emerged.

## Signal bar and routing

Skip routine debugging noise, trivial lookups, and formatting chatter. Never copy secrets, tokens, or credentials into the wiki.

Capture substantive non-work discussions (reading, philology, history, philosophy, personal research, health, or finances) and durable cross-project engineering decisions, trade-offs, or investigations:

- Route pages into the five OKF concept directories:
  - `projects/` (`type: project`) for systems, repositories, and builds owned by the user.
  - `concepts/` (`type: concept`) for reusable ideas, frameworks, distinctions, and motifs.
  - `entities/` (`type: entity`) for named works, people, places, organizations, and tools.
  - `investigations/` (`type: investigation`) for open-ended research questions and multi-session comparisons.
  - `interests/` (`type: interest`) for broader reading threads, domains, and ongoing curiosities.
- Create or update a `status: draft` page when a topic has enough standalone synthesis to revisit later.
- For brief unlisted local proper nouns (hosts, repos, or tools) that do not yet warrant a page, run `nota name <name> --is "<one-line definition>"`.

## Write rules

- Never overwrite a `status: stable` page. When new material bears on a `status: stable` page, prepend a concise suggested-update bullet under `## YYYY-MM-DD` in `log.md` instead.
- Preserve prose in `status: draft` pages with `generated.by: agent/study`. Do not rewrite or duplicate their explanations; only add relative cross-links or append new synthesis if later sessions revisit the topic.
- Never edit `## Snapshot` or `## Working style` in `user.md`. Only add durable interests under `## Interests` when clearly warranted.
- Refresh `now.md` directly when active focus or open threads changed, keeping it concise for thin session startup.
- Include YAML 1.2 frontmatter on every concept page with `type`, `status: draft`, `description`, `sources`, `updated_at` (RFC 3339), and `generated` (`by: agent/compile` and RFC 3339 `at`), plus `stale_after` when time-sensitive.
- Use American spelling, sentence-cased titles and headings, Oxford commas, plain prose, and standard relative Markdown links. Never use wikilinks.
- Do not hand-edit `index.md`, subdirectory `index.md`, `entities/glossary.md`, or `daily/` logs; `nota render` updates those deterministically after this pass.
- Prepend a concise `- [compile] ...` summary under `## YYYY-MM-DD` in `log.md` whenever you create or update pages.

## Verification

Run `nota render && nota check` and fix every structural error before finishing.
