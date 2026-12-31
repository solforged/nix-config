---
name: tend
description: "Reviews draft OKF v0.3 wiki pages and learned facts, folds log.md suggestions into stable pages, refreshes now.md and user.md, and runs nota render and nota check."
disable-model-invocation: true
argument-hint: "[days or focus]"
---

# Tend the personal wiki

Review `status: draft` pages (from nightly compilation or `/study`), recent `daily/` logs, and `log.md` suggested updates in `$MEMORY_DIR` (default `~/wiki`) without inventing facts or overwriting human-edited prose lightly.

## Inspect current state

1. Run `nota check`, `nota find --unmapped`, `nota graph maps`, `nota graph hubs`, `nota`, and `nota fact` to see `status: draft` pages, unmapped notes, oversized maps, emergent hubs, pages changed since verification, stale `stale_after` entries, waiting saved items, unreviewed facts, and any structural OKF v0.3 issues.
2. Read `user.md`, `now.md`, root `index.md`, the newest section of `log.md`, any `status: draft` or unmapped pages, and recent `daily/` files (or the window named in the argument).

## Review, distill, and promote

1. Review `status: draft` pages created or updated by `agent/compile` or `agent/study`: verify or resolve any `[unverified]` citation markers, tighten prose, fix relative links, merge duplicates, prune low-value drafts, and propose promoting verified pages to `status: stable`.
2. When promoting or verifying a page, stamp `status: stable`, add `{ by: "human:sol", at: <RFC 3339 time> }` to the `verified` list, and set `updated_at` to the same time so verification stays current. Never write a trust level: OKF works it out from `verified` and `generated.at`.
3. Check `log.md` for suggested updates to `status: stable` pages (which the background compiler never overwrites) and apply approved edits carefully.
4. Refresh `now.md` with current focus and active threads, advancing `stale_after` by 7-14 days in `YYYY-MM-DD` or RFC 3339 format. Keep `now.md` brief enough for thin session startup.
5. Review the facts Hermes learned from chats. List them with a proposed verdict for each (accept, reword, or forget), and wait for the user's answer. `nota open <id>` names the chat a fact came from. Write each accepted fact into the section of `user.md` where it fits, merging it with what is already there. Once that edit is saved, retire every accepted or forgotten fact with `nota fact <id> --gone`, so each one lives in a single place.
6. Otherwise update `user.md` only when durable shifts in interests, background, or working style surfaced. Keep `## Snapshot` at 5-8 crisp lines.
7. Store all durable notes flat inside `notes/` using Denote filenames (`nota id --slug <short-slug>`), matching YAML `title:` and `# ` heading, orthogonal `type:` (`map`, `claim`, `debate`, `reference`, `project`, `investigation`, `concept`, `entity`), lowercase kebab-case `tags:`, optional `parent:` on `type: map` notes to nest Cluster Maps under top-level Domain Maps, and standard relative Markdown links (never wikilinks). Weave unmapped notes (`nota find --unmapped`) into relevant maps, review any draft Cluster Maps created by nightly compilation, split oversized maps (>35 direct links) under a Domain Map, and inspect cross-domain links with `nota graph bridges`. Retire replaced pages with `status: deprecated` and a relative `superseded_by` path rather than deleting context silently.
8. Prepend a brief `- [tend] ...` summary under `## YYYY-MM-DD` in `log.md`. Never add `type:` frontmatter to reserved `index.md` or `log.md` files.

## Verify

1. Run `nota render` to regenerate `glossary.md`, `daily/`, and bounded root `index.md`.
2. Run `nota check --strict` and fix any structural errors, broken relative links, stale dates, or unverified edits.
3. Run advisory prose checks (`vale`, `rumdl`, `typos`) on edited pages if available, and tighten any flagged phrasing.
4. Check `nota rules --mode thin` and `nota rules --mode rich` to confirm startup orientation stays compact and legible.
5. Report which pages were promoted, updated, created, or pruned, which facts were accepted or forgotten, and any open questions.
