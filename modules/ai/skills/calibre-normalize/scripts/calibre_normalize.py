#!/usr/bin/env python3
"""Normalize metadata in a Calibre library.

Run with calibre-debug so the Calibre database API is available:

    calibre-debug calibre_normalize.py scan --json
    calibre-debug calibre_normalize.py lookup "Some Title" --author "A Name"
    calibre-debug calibre_normalize.py apply plan.json --embed
    calibre-debug calibre_normalize.py import

State lives in ~/.local/state/calibre-normalize/state.json.  The state file
records the baseline book id, normalized book ids, imported file hashes and
the source paths of files imported from the NAS inbox.
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

try:
    from calibre.db.legacy import LibraryDatabase
except Exception:  # pragma: no cover - only when run outside calibre-debug
    LibraryDatabase = None

UTC = datetime.timezone.utc
DEFAULT_INBOX = Path("/Volumes/data/Books/Inbox")
DEFAULT_BACKUP_DIR = Path.home() / ".local/state/calibre-normalize/backups"
BOOK_SUFFIXES = {".pdf", ".epub", ".azw3", ".mobi", ".djvu", ".fb2", ".cbz", ".cbr"}


def state_path() -> Path:
    return Path(
        os.environ.get(
            "CALIBRE_NORMALIZE_STATE",
            str(Path.home() / ".local/state/calibre-normalize/state.json"),
        )
    ).expanduser()


def load_state(create: bool = False) -> dict:
    p = state_path()
    if p.exists():
        return json.loads(p.read_text())
    if not create:
        raise SystemExit(
            f"No state file at {p}. Run `init --baseline <book-id>` first "
            "(for an existing library, use the current maximum book id)."
        )
    return {
        "version": 1,
        "library": None,
        "baseline_id": 0,
        "processed": {},
        "imported": {},
        "sources": {},
    }


def save_state(state: dict) -> None:
    p = state_path()
    p.parent.mkdir(parents=True, exist_ok=True)
    tmp = p.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, indent=2, ensure_ascii=False) + "\n")
    tmp.replace(p)


def find_library(arg: str | None = None) -> Path:
    if arg:
        return Path(arg).expanduser().resolve()
    env = os.environ.get("CALIBRE_LIBRARY")
    if env:
        return Path(env).expanduser().resolve()
    cfg = Path.home() / "Library/Preferences/calibre/global.py.json"
    if cfg.exists():
        try:
            data = json.loads(cfg.read_text())
            p = data.get("library_path")
            if p:
                return Path(p).expanduser().resolve()
        except Exception:
            pass
    for candidate in (Path.home() / "Calibre Library",):
        if (candidate / "metadata.db").exists():
            return candidate
    raise SystemExit("Could not find the Calibre library. Pass --library PATH.")


def find_calibredb() -> str | None:
    return shutil.which("calibredb")


def calibre_gui_pids() -> list[str]:
    """Return PIDs of a running Calibre desktop/server process, if any."""
    try:
        out = subprocess.run(
            ["ps", "-ax", "-o", "pid=,comm="], capture_output=True, text=True, check=False
        ).stdout
    except OSError:
        return []
    pids = []
    for line in out.splitlines():
        bits = line.strip().split(None, 1)
        if len(bits) != 2:
            continue
        pid, comm = bits
        base = os.path.basename(comm)
        if base in ("calibre", "calibre-server"):
            pids.append(pid)
    return pids


def require_closed_gui() -> None:
    pids = calibre_gui_pids()
    if pids:
        raise SystemExit(
            "Calibre is running (pid " + ", ".join(pids) + "). Quit Calibre "
            "completely (not just the window), then run this command again."
        )


def parse_book_ids(value: str | None) -> list[int] | None:
    if not value:
        return None
    ids = []
    for chunk in re.split(r"[, ]+", value.strip()):
        if not chunk:
            continue
        if "-" in chunk:
            start, end = chunk.split("-", 1)
            ids.extend(range(int(start), int(end) + 1))
        else:
            ids.append(int(chunk))
    return ids


def parse_pubdate(value: str) -> datetime.datetime:
    s = str(value).strip()
    m = re.fullmatch(r"(\d{4})(?:-(\d{1,2}))?(?:-(\d{1,2}))?", s)
    if not m:
        raise ValueError(f"pubdate must be YYYY, YYYY-MM, or YYYY-MM-DD: {value!r}")
    year = int(m.group(1))
    month = int(m.group(2) or 1)
    day = int(m.group(3) or 1)
    return datetime.datetime(year, month, day, tzinfo=UTC)


def as_iso_date(value) -> str | None:
    if value is None:
        return None
    s = str(value)
    m = re.match(r"(\d{4}-\d{2}-\d{2})", s)
    return m.group(1) if m else s


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def query_all(conn: sqlite3.Connection, sql: str, params=()) -> list:
    return conn.execute(sql, params).fetchall()


def read_book(conn: sqlite3.Connection, bid: int) -> dict | None:
    row = conn.execute(
        """SELECT b.id, b.title, b.author_sort, b.timestamp, b.pubdate, b.path,
                  s.name, b.series_index
           FROM books b
           LEFT JOIN books_series_link bsl ON bsl.book = b.id
           LEFT JOIN series s ON s.id = bsl.series
           WHERE b.id = ?""",
        (bid,),
    ).fetchone()
    if row is None:
        return None
    authors = [
        r[0]
        for r in conn.execute(
            "SELECT a.name FROM books_authors_link l JOIN authors a ON a.id=l.author "
            "WHERE l.book=? ORDER BY l.id",
            (bid,),
        )
    ]
    publishers = [
        r[0]
        for r in conn.execute(
            "SELECT p.name FROM books_publishers_link l JOIN publishers p ON p.id=l.publisher "
            "WHERE l.book=? ORDER BY l.id",
            (bid,),
        )
    ]
    tags = [
        r[0]
        for r in conn.execute(
            "SELECT t.name FROM books_tags_link l JOIN tags t ON t.id=l.tag "
            "WHERE l.book=? ORDER BY l.id",
            (bid,),
        )
    ]
    identifiers = {
        r[0]: r[1]
        for r in conn.execute(
            "SELECT type, val FROM identifiers WHERE book=? ORDER BY type", (bid,)
        )
    }
    languages = [
        r[0]
        for r in conn.execute(
            "SELECT g.lang_code FROM books_languages_link l JOIN languages g ON g.id=l.lang_code "
            "WHERE l.book=? ORDER BY l.item_order, l.id",
            (bid,),
        )
    ]
    comments = conn.execute("SELECT text FROM comments WHERE book=?", (bid,)).fetchone()
    formats = [
        r[0]
        for r in conn.execute("SELECT format FROM data WHERE book=? ORDER BY format", (bid,))
    ]
    return {
        "id": bid,
        "title": row[1],
        "authors": authors,
        "author_sort": row[2],
        "added": as_iso_date(row[3]),
        "pubdate": as_iso_date(row[4]),
        "path": row[5],
        "series": row[6],
        "series_index": row[7],
        "publisher": publishers[0] if publishers else None,
        "tags": tags,
        "identifiers": identifiers,
        "languages": languages,
        "comments": comments[0] if comments else None,
        "formats": formats,
    }


def suspicion_flags(book: dict) -> list[str]:
    flags = []
    title = book.get("title") or ""
    if re.search(r"z-lib|z-library|1lib|libgen|electronic resource|unknown", title, re.I):
        flags.append("junk title")
    if re.search(r"\|\s*|;\s*$", title):
        flags.append("junk title")
    for author in book.get("authors") or []:
        if "|" in author or author.strip().endswith(";") or author.strip().lower() == "unknown":
            flags.append(f"bad author: {author}")
    if not book.get("publisher"):
        flags.append("missing publisher")
    if not (book.get("identifiers") or {}).get("isbn"):
        flags.append("missing isbn")
    if book.get("pubdate") and book["pubdate"].startswith("0101"):
        flags.append("bad pubdate")
    for tag in book.get("tags") or []:
        if "http" in tag.lower() or "--" in tag or len(tag) > 80:
            flags.append("junk tag")
            break
    return flags


def cmd_scan(args: argparse.Namespace) -> int:
    lib = find_library(args.library)
    db_path = lib / "metadata.db"
    if not db_path.exists():
        raise SystemExit(f"No metadata.db at {lib}")
    state = load_state()
    if state.get("library") and Path(state["library"]) != lib:
        print(
            f"warning: state file is for {state['library']}, scanning {lib}",
            file=sys.stderr,
        )
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    conn.row_factory = sqlite3.Row
    try:
        explicit = parse_book_ids(args.ids)
        if explicit is not None:
            ids = explicit
        elif args.all:
            ids = [r[0] for r in conn.execute("SELECT id FROM books ORDER BY id")]
        else:
            baseline = int(state.get("baseline_id") or 0)
            processed = set(state.get("processed") or {})
            ids = [
                r[0]
                for r in conn.execute("SELECT id FROM books WHERE id > ? ORDER BY id", (baseline,))
                if str(r[0]) not in processed
            ]
        books = []
        for bid in ids:
            book = read_book(conn, bid)
            if book is None:
                print(f"warning: book id {bid} not found", file=sys.stderr)
                continue
            book["flags"] = suspicion_flags(book)
            books.append(book)
    finally:
        conn.close()

    if args.json:
        print(json.dumps(books, indent=2, ensure_ascii=False))
    else:
        if not books:
            print("No books to normalize.")
        for b in books:
            tags = f" flags={','.join(b['flags'])}" if b["flags"] else ""
            print(
                f"{b['id']}: {b['title']} | {', '.join(b['authors'])} | "
                f"pub={b['pubdate']} | pub={b['publisher']} | {','.join(b['formats'])}{tags}"
            )
    return 0


def author_sort_parts(authors: list[str], author_sort: str) -> list[str]:
    parts = [p.strip() for p in author_sort.split(" & ")]
    if len(parts) == len(authors):
        return parts
    if len(authors) == 1:
        return [author_sort]
    # Match each sort part to its author by surname.
    out = []
    for author in authors:
        surname = author.split()[-1].lower()
        match = next((p for p in parts if p.split(",", 1)[0].strip().lower() == surname), None)
        if match is None:
            raise ValueError(f"cannot match {author!r} to author_sort {author_sort!r}")
        out.append(match)
    return out


def derive_author_sort(authors: list[str]) -> str:
    parts = []
    for author in authors:
        bits = author.strip().split()
        if len(bits) < 2:
            parts.append(author.strip())
        else:
            parts.append(f"{bits[-1]}, {' '.join(bits[:-1])}")
    return " & ".join(parts)


def apply_one(db, bid: int, spec: dict) -> list[str]:
    """Apply one book's specification using LibraryDatabase setters."""
    changed = []
    title = spec.get("title")
    if title is not None:
        db.set_title(bid, str(title))
        changed.append("title")

    authors = spec.get("authors")
    author_sort = spec.get("author_sort")
    if authors is not None:
        if not isinstance(authors, list) or not authors or not all(isinstance(a, str) for a in authors):
            raise ValueError(f"{bid}: authors must be a non-empty list of strings")
        authors = [a.strip() for a in authors if a.strip()]
        if not authors:
            raise ValueError(f"{bid}: authors is empty")
        if author_sort is None:
            author_sort = derive_author_sort(authors)
        parts = author_sort_parts(authors, author_sort)
        # Calibre re-derives the authors-table sort in set_authors/set_author_sort;
        # set the per-author sort first so case changes do not leave uppercase
        # sort keys behind.
        for name, part in zip(authors, parts):
            aid = db.get_author_id(name)
            if aid is not None:
                db.set_sort_field_for_author(aid, part)
        db.set_authors(bid, authors, allow_case_change=True)
        changed.append("authors")
    if author_sort is not None:
        db.set_author_sort(bid, str(author_sort))
        changed.append("author_sort")

    if "pubdate" in spec and spec["pubdate"] is not None:
        db.set_pubdate(bid, parse_pubdate(spec["pubdate"]))
        changed.append("pubdate")

    if "publisher" in spec:
        publisher = spec["publisher"]
        if publisher:
            db.set_publisher(bid, str(publisher), allow_case_change=True)
        else:
            db.set_publisher(bid, "")
        changed.append("publisher")

    if "identifiers" in spec:
        ids = spec["identifiers"]
        if ids is None:
            ids = {}
        if not isinstance(ids, dict):
            raise ValueError(f"{bid}: identifiers must be an object")
        db.set_identifiers(bid, {str(k): str(v) for k, v in ids.items()})
        changed.append("identifiers")

    if "series" in spec:
        series = spec["series"]
        if series:
            db.set_series(bid, str(series), allow_case_change=True)
        else:
            db.set_series(bid, None)
        changed.append("series")
    if "series_index" in spec:
        db.set_series_index(bid, float(spec["series_index"]))
        changed.append("series_index")

    if "tags" in spec:
        tags = spec["tags"] or []
        if not isinstance(tags, list):
            raise ValueError(f"{bid}: tags must be a list")
        db.set_tags(bid, [str(t) for t in tags])
        changed.append("tags")

    if "comments" in spec:
        comments = spec["comments"]
        db.set_comment(bid, "" if comments is None else str(comments))
        changed.append("comments")

    if "languages" in spec:
        langs = spec["languages"] or []
        if not isinstance(langs, list):
            raise ValueError(f"{bid}: languages must be a list of language codes")
        db.set_languages(bid, [str(l) for l in langs])
        changed.append("languages")

    return changed


def backup_metadata(lib: Path, backup_dir: Path, keep: int = 5) -> Path:
    backup_dir.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y%m%dT%H%M%S")
    dst = backup_dir / f"metadata-{stamp}.db"
    if dst.exists():
        dst = backup_dir / f"metadata-{stamp}-{os.getpid()}.db"
    src = sqlite3.connect(lib / "metadata.db")
    out = sqlite3.connect(dst)
    try:
        src.backup(out)
        out.commit()
    finally:
        out.close()
        src.close()
    backups = sorted(backup_dir.glob("metadata-*.db"))
    for old in backups[:-keep]:
        old.unlink()
    return dst


def verify_book(conn: sqlite3.Connection, bid: int, spec: dict, lib: Path) -> list[str]:
    errors = []
    book = read_book(conn, bid)
    if book is None:
        return [f"{bid}: missing after apply"]
    if spec.get("title") is not None and book["title"] != spec["title"]:
        errors.append(f"{bid}: title {book['title']!r} != {spec['title']!r}")
    if spec.get("authors") is not None and book["authors"] != [a.strip() for a in spec["authors"]]:
        errors.append(f"{bid}: authors {book['authors']!r} != {spec['authors']!r}")
    expected_sort = spec.get("author_sort")
    if spec.get("authors") is not None and expected_sort is None:
        expected_sort = derive_author_sort(spec["authors"])
    if expected_sort is not None:
        if book["author_sort"] != expected_sort:
            errors.append(f"{bid}: author_sort {book['author_sort']!r} != {expected_sort!r}")
        # The authors table sort is what normally goes stale on case fixes.
        for author, part in zip(
            spec.get("authors") or [], author_sort_parts([a.strip() for a in spec.get("authors") or []], expected_sort)
        ):
            row = conn.execute("SELECT sort FROM authors WHERE name=?", (author,)).fetchone()
            if row is not None and row[0] != part:
                errors.append(f"{bid}: authors.sort for {author!r} is {row[0]!r}, expected {part!r}")
    if "pubdate" in spec and spec["pubdate"] is not None:
        expected = parse_pubdate(spec["pubdate"]).date().isoformat()
        if book["pubdate"] != expected:
            errors.append(f"{bid}: pubdate {book['pubdate']!r} != {expected!r}")
    if "publisher" in spec:
        expected_pub = spec["publisher"] or None
        if book["publisher"] != expected_pub:
            errors.append(f"{bid}: publisher {book['publisher']!r} != {expected_pub!r}")
    if "identifiers" in spec:
        expected_ids = {str(k): str(v) for k, v in (spec["identifiers"] or {}).items()}
        if book["identifiers"] != expected_ids:
            errors.append(f"{bid}: identifiers {book['identifiers']!r} != {expected_ids!r}")
    if "series" in spec:
        expected_series = spec["series"] or None
        if book["series"] != expected_series:
            errors.append(f"{bid}: series {book['series']!r} != {expected_series!r}")
    if "series_index" in spec:
        if book["series_index"] != float(spec["series_index"]):
            errors.append(f"{bid}: series_index {book['series_index']!r} != {spec['series_index']!r}")
    if "tags" in spec:
        expected_tags = [str(t) for t in (spec["tags"] or [])]
        if sorted(book["tags"]) != sorted(expected_tags):
            errors.append(f"{bid}: tags {book['tags']!r} != {expected_tags!r}")
    if "comments" in spec:
        expected_comments = "" if spec["comments"] is None else str(spec["comments"])
        if (book["comments"] or "") != expected_comments:
            errors.append(f"{bid}: comments mismatch")
    if "languages" in spec:
        expected_langs = [str(x) for x in (spec["languages"] or [])]
        if book["languages"] != expected_langs:
            errors.append(f"{bid}: languages {book['languages']!r} != {expected_langs!r}")
    if not (lib / book["path"]).is_dir():
        errors.append(f"{bid}: book directory missing at {book['path']!r}")
    return errors


def cmd_apply(args: argparse.Namespace) -> int:
    if LibraryDatabase is None:
        raise SystemExit("Run this command with calibre-debug so the Calibre API is available.")
    lib = find_library(args.library)
    plan = json.loads(Path(args.plan).read_text())
    books = plan.get("books")
    if not isinstance(books, dict) or not books:
        raise SystemExit("Plan must contain a non-empty `books` object keyed by book id.")
    specs = {}
    for key, spec in books.items():
        if not str(key).isdigit():
            raise SystemExit(f"Bad book id in plan: {key!r}")
        if not isinstance(spec, dict):
            raise SystemExit(f"Plan entry for {key} must be an object")
        specs[int(key)] = spec
    require_closed_gui()

    state = load_state(create=True)
    if state.get("library") and Path(state["library"]) != lib:
        raise SystemExit(f"State file is for {state['library']}, not {lib}")
    state["library"] = str(lib)

    backup_dir = Path(args.backup_dir).expanduser() if args.backup_dir else DEFAULT_BACKUP_DIR
    backup = backup_metadata(lib, backup_dir, keep=args.keep_backups)
    print(f"backup: {backup}")

    db = LibraryDatabase(str(lib), read_only=False)
    try:
        for bid, spec in specs.items():
            # Ensure the id exists before touching anything.
            exists = sqlite3.connect(lib / "metadata.db").execute(
                "SELECT 1 FROM books WHERE id=?", (bid,)
            ).fetchone()
            if not exists:
                raise SystemExit(f"Book id {bid} does not exist")
            changed = apply_one(db, bid, spec)
            print(f"{bid}: {', '.join(changed)}")
        db.commit()
    finally:
        db.close()

    conn = sqlite3.connect(lib / "metadata.db")
    errors = []
    try:
        integrity = conn.execute("PRAGMA integrity_check").fetchone()[0]
        if integrity != "ok":
            errors.append(f"PRAGMA integrity_check: {integrity}")
        for bid, spec in specs.items():
            errors.extend(verify_book(conn, bid, spec, lib))
    finally:
        conn.close()

    if errors:
        for err in errors:
            print("VERIFY FAILED:", err, file=sys.stderr)
        print(f"Backup kept at {backup}", file=sys.stderr)
        return 1
    print(f"verified {len(specs)} book(s)")

    calibredb = find_calibredb()
    if not args.skip_opf and calibredb:
        r = subprocess.run(
            [calibredb, "--library-path", str(lib), "backup_metadata"],
            capture_output=True,
            text=True,
        )
        if r.returncode != 0:
            print("warning: OPF refresh failed:\n" + (r.stderr or r.stdout)[-800:], file=sys.stderr)
        else:
            print("OPF metadata refreshed")
    if args.embed and calibredb:
        ids = [str(i) for i in specs]
        r = subprocess.run(
            [calibredb, "--library-path", str(lib), "embed_metadata", *ids],
            capture_output=True,
            text=True,
        )
        if r.returncode != 0:
            print("warning: embed_metadata failed:\n" + (r.stderr or r.stdout)[-800:], file=sys.stderr)
        else:
            print(f"embedded metadata into {len(ids)} file(s)")

    now = datetime.datetime.now(UTC).isoformat(timespec="seconds")
    for bid, spec in specs.items():
        conn = sqlite3.connect(lib / "metadata.db")
        try:
            book = read_book(conn, bid)
        finally:
            conn.close()
        state.setdefault("processed", {})[str(bid)] = {
            "at": now,
            "title": book["title"] if book else None,
            "author_sort": book["author_sort"] if book else None,
        }
        if args.delete_sources:
            src_rec = (state.get("sources") or {}).get(str(bid))
            if src_rec:
                src = Path(src_rec["path"])
                if src.exists() and sha256_file(src) == src_rec["sha256"]:
                    src.unlink()
                    print(f"removed source {src}")
                elif src.exists():
                    print(f"warning: source changed, not removed: {src}", file=sys.stderr)
                state.get("sources", {}).pop(str(bid), None)
    save_state(state)
    print(f"state updated: {state_path()}")
    return 0


def ol_get(url: str) -> dict:
    req = urllib.request.Request(url, headers={"User-Agent": "calibre-normalize/1.0"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.load(r)


def cmd_lookup(args: argparse.Namespace) -> int:
    if args.isbn:
        try:
            ed = ol_get(f"https://openlibrary.org/isbn/{urllib.parse.quote(args.isbn)}.json")
            print(
                json.dumps(
                    {
                        "title": ed.get("title"),
                        "subtitle": ed.get("subtitle"),
                        "authors": ed.get("by_statement"),
                        "publisher": ed.get("publishers"),
                        "pubdate": ed.get("publish_date"),
                        "isbn": (ed.get("isbn_13") or []) + (ed.get("isbn_10") or []),
                        "places": ed.get("publish_places"),
                        "pages": ed.get("number_of_pages"),
                    },
                    indent=2,
                    ensure_ascii=False,
                )
            )
        except Exception as e:
            raise SystemExit(f"Open Library lookup failed: {e}")
        return 0
    params = {
        "fields": "key,title,author_name,first_publish_year,publish_year,publisher,isbn,edition_count",
        "limit": str(args.limit),
    }
    if args.title:
        params["title"] = args.title
    if args.author:
        params["author"] = args.author
    url = "https://openlibrary.org/search.json?" + urllib.parse.urlencode(params)
    try:
        data = ol_get(url)
    except Exception as e:
        raise SystemExit(f"Open Library lookup failed: {e}")
    docs = data.get("docs") or []
    if not docs:
        print("No Open Library matches.", file=sys.stderr)
        return 1
    out = []
    for doc in docs:
        entry = {
            "key": doc.get("key"),
            "title": doc.get("title"),
            "authors": doc.get("author_name"),
            "first_publish_year": doc.get("first_publish_year"),
            "publish_years": (doc.get("publish_year") or [])[:12],
            "publishers": (doc.get("publisher") or [])[:12],
            "isbns": (doc.get("isbn") or [])[:20],
        }
        out.append(entry)
        if args.editions and doc.get("key"):
            try:
                ed = ol_get(f"https://openlibrary.org{doc['key']}/editions.json?limit=20")
                entry["editions"] = [
                    {
                        "title": e.get("title"),
                        "subtitle": e.get("subtitle"),
                        "publish_date": e.get("publish_date"),
                        "publishers": e.get("publishers"),
                        "isbn": (e.get("isbn_13") or []) + (e.get("isbn_10") or []),
                        "by_statement": e.get("by_statement"),
                    }
                    for e in (ed.get("entries") or [])
                ]
            except Exception as e:
                entry["editions_error"] = str(e)
    print(json.dumps(out, indent=2, ensure_ascii=False))
    return 0


def find_inbox_files(inbox: Path) -> list[Path]:
    if not inbox.is_dir():
        return []
    return sorted(
        p for p in inbox.iterdir()
        if p.is_file() and p.suffix.lower() in BOOK_SUFFIXES and not p.name.startswith(".")
    )


def cmd_import(args: argparse.Namespace) -> int:
    require_closed_gui()
    lib = find_library(args.library)
    state = load_state(create=True)
    if state.get("library") and Path(state["library"]) != lib:
        raise SystemExit(f"State file is for {state['library']}, not {lib}")
    state["library"] = str(lib)
    calibredb = find_calibredb()
    if not calibredb:
        raise SystemExit("calibredb not found on PATH")
    inbox = Path(args.inbox).expanduser() if args.inbox else DEFAULT_INBOX
    files = [Path(p).expanduser() for p in args.files] if args.files else find_inbox_files(inbox)
    if not files:
        print(f"No book files in {inbox}")
        return 0
    imported_hashes = state.setdefault("imported", {})
    for f in files:
        if not f.is_file():
            print(f"skip (not a file): {f}", file=sys.stderr)
            continue
        sha = sha256_file(f)
        if sha in imported_hashes:
            print(f"already imported: {f.name} (book {imported_hashes[sha].get('id')})")
            continue
        conn = sqlite3.connect(lib / "metadata.db")
        before = {r[0] for r in conn.execute("SELECT id FROM books")}
        conn.close()
        r = subprocess.run(
            [calibredb, "--library-path", str(lib), "add", str(f)],
            capture_output=True,
            text=True,
        )
        conn = sqlite3.connect(lib / "metadata.db")
        after = {row[0] for row in conn.execute("SELECT id FROM books")}
        conn.close()
        new_ids = sorted(after - before)
        output = (r.stdout + r.stderr).strip()
        if not new_ids:
            print(f"not imported (duplicate or error): {f.name}\n{output}", file=sys.stderr)
            continue
        bid = new_ids[-1]
        imported_hashes[sha] = {"id": bid, "file": str(f), "at": datetime.datetime.now(UTC).isoformat(timespec="seconds")}
        state.setdefault("sources", {})[str(bid)] = {"path": str(f), "sha256": sha}
        save_state(state)
        print(f"imported {f.name} -> book {bid}")
    return 0


def cmd_init(args: argparse.Namespace) -> int:
    lib = find_library(args.library)
    db_path = lib / "metadata.db"
    if not db_path.exists():
        raise SystemExit(f"No metadata.db at {lib}")
    state = load_state(create=True)
    conn = sqlite3.connect(db_path)
    max_id = conn.execute("SELECT MAX(id) FROM books").fetchone()[0] or 0
    conn.close()
    baseline = args.baseline if args.baseline is not None else max_id
    if args.baseline is None:
        print(f"Initializing baseline to current maximum book id {baseline}.")
    state["library"] = str(lib)
    state["baseline_id"] = int(baseline)
    save_state(state)
    print(f"state: {state_path()} (baseline_id={baseline})")
    return 0


def cmd_status(args: argparse.Namespace) -> int:
    state = load_state()
    print(json.dumps(state, indent=2, ensure_ascii=False))
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("scan", help="Show books that have not been normalized")
    p.add_argument("--library")
    p.add_argument("--ids", help="Comma-separated book ids (accepts ranges like 1-3)")
    p.add_argument("--all", action="store_true", help="Scan every book in the library")
    p.add_argument("--json", action="store_true", help="Machine-readable output")
    p.set_defaults(func=cmd_scan)

    p = sub.add_parser("apply", help="Apply a JSON metadata plan")
    p.add_argument("plan")
    p.add_argument("--library")
    p.add_argument("--embed", action="store_true", help="Embed metadata into the book files")
    p.add_argument("--skip-opf", action="store_true", help="Skip OPF sidecar refresh")
    p.add_argument("--delete-sources", action="store_true", help="Delete verified inbox source files")
    p.add_argument("--backup-dir")
    p.add_argument("--keep-backups", type=int, default=5)
    p.set_defaults(func=cmd_apply)

    p = sub.add_parser("lookup", help="Query Open Library for canonical edition metadata")
    p.add_argument("title", nargs="?")
    p.add_argument("--author")
    p.add_argument("--isbn")
    p.add_argument("--limit", type=int, default=5)
    p.add_argument("--editions", action="store_true")
    p.set_defaults(func=cmd_lookup)

    p = sub.add_parser("import", help="Import new book files from the inbox into Calibre")
    p.add_argument("files", nargs="*", help="Specific files (default: every book in the inbox)")
    p.add_argument("--inbox", default=str(DEFAULT_INBOX))
    p.add_argument("--library")
    p.set_defaults(func=cmd_import)

    p = sub.add_parser("init", help="Initialize the state file")
    p.add_argument("--library")
    p.add_argument("--baseline", type=int)
    p.set_defaults(func=cmd_init)

    p = sub.add_parser("status", help="Show state")
    p.set_defaults(func=cmd_status)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
