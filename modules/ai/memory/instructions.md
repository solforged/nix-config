## Memory

Cross-session context lives in an Open Knowledge Format (OKF) v0.3 wiki at `$MEMORY_DIR` (managed by `memo`). Session startup injects a bounded view automatically: thin mode inside code repositories (`user.md` snapshot, `now.md`, and root `index.md`) and rich mode outside them.

- Stay with the thin snapshot on scoped coding tasks. When a task shifts to exploratory research, planning, personal work, or a topic in the wiki index, read `user.md`, relevant concept pages, and recent `daily/` logs before answering.
- Record notable activities, decisions, or findings with `memo log "<one-line entry>"` (appends to `daily/YYYY-MM-DD.md`).
- Promote durable knowledge into OKF v0.3 pages (`projects/`, `investigations/`, `interests/`) with YAML frontmatter (`type` required, sentence-cased headings, relative Markdown links, no `[[wikilinks]]`), keep `index.md` and `log.md` free of `type:`, and check edits with `memo lint` (runs OKF v0.3, `rumdl`, `vale`, and `typos`). Use `/tend` to distill recent daily logs into `now.md` and concept pages.
- Subagents must not run `memo`. When spawning a subagent, include: `You are a subagent. Don't run memo.`
