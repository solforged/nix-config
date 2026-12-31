---
name: calibre-normalize
description: "Imports newly downloaded books from the NAS inbox into Calibre and normalizes their metadata from Open Library and the files themselves."
disable-model-invocation: true
argument-hint: "[inbox file | book id | plan.json]"
---

# Normalize Calibre metadata

Normalize newly imported books in the Calibre library and, when files are waiting in
`/Volumes/data/Books/Inbox` (the NAS `data` share), import them first.

## Paths and state

- Calibre library: `~/Calibre Library` (or the `library_path` in Calibre's settings).
- When a book has both a PDF and a converted EPUB, both formats belong on the same
  Calibre record (PDF first; attach the EPUB with `add_format --dont-replace`).
- Script: `~/.omp/agent/skills/calibre-normalize/scripts/calibre_normalize.py`.
- Inbox: `/Volumes/data/Books/Inbox` on `hyperion` (NAS path `/tank/data/Books/Inbox`).
- State: `~/.local/state/calibre-normalize/state.json`. It tracks the baseline id,
  normalized ids, inbox file hashes, and source paths.
- Automatic snapshots: `~/.local/state/calibre-normalize/backups/` (keeps the last five;
  created by `apply`).

All commands below run through `calibre-debug` so the Calibre database API is available.
The `-e` form and the `--` separator are required so Calibre passes the options to the
script instead of parsing them itself:

```sh
S=~/.omp/agent/skills/calibre-normalize/scripts/calibre_normalize.py
calibre-debug -e "$S" -- <command>
```

Calibre must be fully quit before `import` or `apply`; the script refuses to write while
the desktop app is running. Never kill Calibre without asking.

## Flow

1. **Check for inbox files and state.**
   - If the state file is missing for an existing library, initialize it at the current
     maximum book id: `calibre-debug -e "$S" -- init`. Otherwise, do not reset the baseline.
   - List `$INBOX` for book files (`.pdf`, `.epub`, `.azw3`, `.mobi`, ...). If there are
     any, ask the user to quit Calibre if it is open, then run:
     `calibre-debug -e "$S" -- import` (or pass specific files). The script adds each file
     through `calibredb add` and records its source path and sha256.
2. **Find work.**
   - `calibre-debug -e "$S" -- scan --json` returns books above the baseline that have not been
     normalized yet, including current metadata and `flags` for obvious junk.
   - If the user named specific book ids, pass `--ids 3564,3565` or use `--all` when asked
     to audit the whole library.
3. **Research each book.**
   - Use the embedded file metadata and the actual front matter as evidence:
     `ebook-meta <file>` for title/author/publisher/ISBN; for EPUBs inspect the copyright
     page in the archive; for PDFs read pages 1–6 (for example with
     `uv run --with pypdf python - <<'PY' ...`).
   - Query Open Library: `calibre-debug -e "$S" -- lookup "TITLE" --author "AUTHOR"` (add
     `--editions` to see edition dates/ISBNs; `--isbn` for a specific edition). Use
     `web_search` when Open Library lacks the edition or conflicts with the file.
   - Prefer the edition actually present in the file: title/subtitle, author names cleaned
     of shell/pipe/semicolon artifacts, publication date or year, publisher, ISBN, series
     and series index when present, and language.
   - Never invent an exact day from a copyright year. Use a known date, a month if known,
     or just the year. If a translator/editor matters, put a short note in `comments`
     rather than abusing author or tags.
4. **Build a plan and apply it.**
   - Write a JSON file (for example `/tmp/calibre-plan.json`):
     ```json
     {
       "books": {
         "3564": {
           "title": "Greek Religion: Archaic and Classical",
           "authors": ["Walter Burkert"],
           "author_sort": "Burkert, Walter",
           "pubdate": "2013-05-30",
           "publisher": "Wiley-Blackwell",
           "identifiers": {"isbn": "9781118724989"},
           "series": null,
           "tags": [],
           "languages": ["eng"]
         }
       }
     }
     ```
   - Omitted fields are left untouched. `tags: []` clears junk tags, `identifiers: {}`
     clears identifiers, `series: null` clears a series, and `publisher: null` clears a
     publisher. `authors` without `author_sort` derives the usual `Last, First` sort.
   - Run `calibre-debug -e "$S" -- apply /tmp/calibre-plan.json --embed` (add
     `--delete-sources` to remove inbox files whose sha256 still matches after import).
     The script checks Calibre is closed, snapshots `metadata.db`, applies through
     Calibre's API, verifies the stored values and every book directory, refreshes OPF
     sidecars, embeds metadata into book files, and records the ids in state.
   - If verification fails, report the backup path printed by the script and stop; do not
     hand-edit `metadata.db`.
5. **Attach companion EPUBs.** Whenever a record has a PDF and an EPUB converted from that
   PDF exists beside it (for example under `~/Documents/Books/<Author>/<Title>/`, or in
   the inbox), attach the EPUB without replacing existing formats while Calibre is closed:
   `calibredb --library-path "$LIB" add_format --dont-replace <id> "<epub>"`.
   Check the result with `calibredb --library-path "$LIB" show_metadata <id>` and refresh
   the sidecar with `calibredb --library-path "$LIB" backup_metadata` if needed. Keep the
   PDF as the primary file; the EPUB is an additional format on the same record.
6. **Report.** Give a compact table of id, final title/author/date/publisher/ISBN and any
   fields left intentionally blank, plus the script's verification result.
