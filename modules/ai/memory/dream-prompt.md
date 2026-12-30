<!-- memo-dream -->

# Nightly wiki dream

Distill the harvested conversation transcripts below into the personal OKF v0.3 wiki in the current working directory.

## Inspect first

Read `index.md`, `user.md`, `now.md`, recent `daily/` logs, and any existing pages related to topics in the transcript digest. Deduplicate against entries already captured via `memo log` and existing pages so you never repeat settled milestones unless the transcript adds meaningful synthesis, reusable concepts, or unresolved questions.

## Signal bar and routing

Skip trivial lookups, routine debugging chatter, and formatting churn. Never write secrets, tokens, or credentials into the wiki.

Capture substantive non-work discussions (reading, literature, history, philosophy, personal research, health, or finances) and unlogged engineering decisions or reusable concepts:

- Append concise timestamped pointers to the matching `daily/YYYY-MM-DD.md` using the local date and `HH:MM` timestamp from the digest, linking any created or updated pages with relative Markdown paths.
- Create or update a `status: draft` page immediately whenever a topic has enough standalone synthesis to be worth revisiting, adding frontmatter `aliases` for recurring acronyms or alternate names. When a transcript defines a brief local acronym, host, or procedure that does not warrant its own page, append a compact entry to `entities/glossary.md` via `memo term add`.
- Route pages into the five OKF concept directories:
  - `projects/` (`type: project`) for systems, repositories, and builds owned by the user.
  - `concepts/` (`type: concept`) for reusable ideas, frameworks, distinctions, and motifs.
  - `entities/` (`type: entity`) for named works, people, places, organizations, and tools.
  - `investigations/` (`type: investigation`) for open-ended research questions and multi-session comparisons.
  - `interests/` (`type: interest`) for broader reading threads, domains, and ongoing curiosities.

## Write rules

- Never overwrite a `status: stable` page. When new material bears on a `status: stable` page, add a concise suggested-update bullet in `daily/YYYY-MM-DD.md` and `log.md` instead.
- Include YAML 1.2 frontmatter on every concept page with `type`, `status: draft`, `description`, and `generated` (`by: agent/dream` and an RFC 3339 `at` timestamp), plus `stale_after` when time-sensitive.
- Use American spelling, sentence-cased titles and headings, Oxford commas, plain prose without filler transitions or em-dash overuse, and relative Markdown links (never `[[wikilinks]]`).
- Keep root `index.md` counts and subdirectory `index.md` page lists accurate, without adding `type:` frontmatter to any `index.md` or `log.md`.
- Update `user.md` under `## Interests` only when a durable interest surfaces; never edit `## Snapshot` or `## Working style`.
- Update `now.md` only when active focus changed, keeping it concise for thin session wake.
- Prepend a brief `- [dream] ...` summary under `## YYYY-MM-DD` in `log.md` when you made changes.

## Verification

Run `memo lint` and fix every error (OKF v0.3, `rumdl`, `vale`, and `typos`) plus any Vale suggestions on pages you created or edited. Stop only when `memo lint` exits cleanly with zero errors.
