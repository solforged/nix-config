---
name: tend
description: "Reviews draft wiki pages and recent daily activity logs, refreshes now.md and user.md, promotes or prunes OKF v0.3 pages, and verifies conformance with memo lint."
disable-model-invocation: true
argument-hint: "[days or focus]"
---

# Tend the personal wiki

Review dreamed `status: draft` pages and consolidate recent daily logs in `$MEMORY_DIR` (default `~/wiki`) into current OKF v0.3 pages without inventing facts or overwriting human-edited prose lightly.

## Inspect current state

1. Run `memo status` and `memo lint` to see `status: draft` pages awaiting review, pending spool batches, stale concepts (`stale_after`), un-tended `daily/YYYY-MM-DD.md` logs, and any conformance errors.
2. Read `user.md`, `now.md`, root `index.md`, the newest heading in `log.md`, any `status: draft` pages, and recent `daily/` files (or the window requested in the argument).

## Review, distill, and update

1. Review `status: draft` pages created or updated by nightly dreaming: tighten prose, fix links, merge duplicates, prune low-value drafts, and propose promoting verified pages to `status: stable`.
2. Check `daily/` and `log.md` for suggested updates to `status: stable` pages (which nightly dreaming never overwrites) and apply approved edits carefully.
3. Refresh `now.md` with current focus and active threads, advancing `stale_after` by 7-14 days in RFC 3339 format (`YYYY-MM-DDTHH:MM:SSZ`). Keep `now.md` brief enough for thin session wake.
4. Update `user.md` when durable shifts in interests, background, or working style surfaced. Keep `## Snapshot` at 5-8 crisp lines.
5. Route durable pages across the five OKF concept directories:
   - `projects/` (`type: project`) for systems, repositories, and builds owned by the user.
   - `concepts/` (`type: concept`) for reusable ideas, frameworks, distinctions, and motifs.
   - `entities/` (`type: entity`) for named works, people, places, organizations, and tools.
   - `investigations/` (`type: investigation`) for open-ended research questions and multi-session comparisons.
   - `interests/` (`type: interest`) for broader reading threads, domains, and ongoing curiosities.
   - Include YAML 1.2 frontmatter with a non-empty `type`, `status` (`draft`, `stable`, `deprecated`), `description`, `sources`, `generated`, and `stale_after` where appropriate.
   - Use sentence-cased headings and relative CommonMark links (never `[[wikilinks]]`).
   - Retire replaced pages with `status: deprecated` and a relative `superseded_by` path rather than deleting context silently.
6. Keep root `index.md` and subdirectory `index.md` maps accurate, and prepend a brief `## YYYY-MM-DD` bullet summary to `log.md`. Never add `type:` frontmatter to reserved `index.md` or `log.md` files.

## Verify

1. Run `memo lint --strict` (enforces OKF v0.3 conformance, `rumdl` including sentence-cased headings, `vale` `LLMTics`, and `typos`) and fix any errors or broken relative links.
2. Run `memo wake --mode thin` and `memo wake --mode rich` to confirm both views stay concise and legible.
3. Report which pages were promoted, updated, created, or pruned, plus any open questions or pending spool batches.
