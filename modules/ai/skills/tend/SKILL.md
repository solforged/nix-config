---
name: tend
description: "Distills recent daily activity logs into now.md, user.md, and OKF v0.3 wiki concept pages, then verifies conformance with memo lint."
disable-model-invocation: true
argument-hint: "[days or focus]"
---

# Tend the personal wiki

Consolidate raw daily activity logs in `$MEMORY_DIR` (default `~/wiki`) into current OKF v0.3 concept pages without inventing facts or overwriting human-edited prose lightly.

## Inspect current state

1. Run `memo status` and `memo lint` to see un-tended `daily/YYYY-MM-DD.md` logs, stale concepts (`stale_after`), and any conformance errors.
2. Read `user.md`, `now.md`, root `index.md`, the newest heading in `log.md`, and every `daily/` file newer than the latest `log.md` date (or the window requested in the argument).

## Distill and update

1. Refresh `now.md` with current focus and active threads, advancing `stale_after` by 7–14 days in RFC 3339 format (`YYYY-MM-DDTHH:MM:SSZ`). Keep `now.md` brief enough for thin session wake.
2. Update `user.md` only when a durable shift in interests, background, or working style surfaced. Keep `## Snapshot` at 5–8 crisp lines.
3. Promote recurring investigations, projects, or interests into dedicated concept files under `projects/`, `investigations/`, or `interests/`:
   - Include YAML 1.2 frontmatter with a non-empty `type`, optional `status` (`draft`, `stable`, `deprecated`), `description`, `sources`, `generated`, and `stale_after`.
   - Use sentence-cased headings and relative CommonMark links (never `[[wikilinks]]`).
   - Retire replaced pages with `status: deprecated` and a relative `superseded_by` path rather than deleting context silently.
4. Keep root `index.md` updated as a concise progressive-disclosure map and prepend a brief `## YYYY-MM-DD` bullet summary to `log.md`. Never add `type:` frontmatter to reserved `index.md` or `log.md` files.

## Verify

1. Run `memo lint --strict` (enforces OKF v0.3 conformance, `rumdl` including sentence-cased headings, `vale` `LLMTics`, and `typos`) and fix any errors or broken relative links.
2. Run `memo wake --mode thin` and `memo wake --mode rich` to confirm both views stay concise and legible.
3. Report which pages were created, updated, or refreshed, plus any open questions or stale concepts that need human verification.
