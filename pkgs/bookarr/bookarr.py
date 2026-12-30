#!/usr/bin/env python3
"""bookarr: personal book request queue for Project Gutenberg and Many Archives.

A request is queued in SQLite, searched against Project Gutenberg first and
Many Archives (libgen catalogue) second, optionally auto-selected, downloaded,
verified, and imported into the NAS book library.
"""

from __future__ import annotations

import json
import os
import re
import sqlite3
import sys
import threading
import traceback
import unicodedata
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
from contextlib import closing
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

DB_PATH = os.environ.get("BOOKARR_DB", os.path.join(os.getcwd(), "bookarr.sqlite3"))
LIBRARY_DIR = Path(os.environ.get("BOOKARR_LIBRARY", "/mnt/nineveh/media/Books"))
HOST = os.environ.get("BOOKARR_HOST", "127.0.0.1")
PORT = int(os.environ.get("BOOKARR_PORT", "8790"))
MAX_DOWNLOAD_BYTES = int(os.environ.get("BOOKARR_MAX_BYTES", str(512 * 1024 * 1024)))
USER_AGENT = "bookarr/0.1 (personal book library)"

GUTENBERG = "https://www.gutenberg.org"
MANYARCHIVES = "https://manyarchives.org"
ATOM = "{http://www.w3.org/2005/Atom}"

LANGUAGE_NAMES = {
    "ar": "arabic",
    "cs": "czech",
    "da": "danish",
    "de": "german",
    "el": "greek",
    "en": "english",
    "es": "spanish",
    "fi": "finnish",
    "fr": "french",
    "he": "hebrew",
    "hu": "hungarian",
    "is": "icelandic",
    "it": "italian",
    "ja": "japanese",
    "ko": "korean",
    "la": "latin",
    "nl": "dutch",
    "no": "norwegian",
    "pl": "polish",
    "pt": "portuguese",
    "ro": "romanian",
    "ru": "russian",
    "sv": "swedish",
    "tr": "turkish",
    "zh": "chinese",
}

SOURCE_RANK = {"gutenberg": 0, "libgen": 1}
FORMAT_RANK = {"epub": 0, "pdf": 1}

WAKE = threading.Event()

SCHEMA = """
CREATE TABLE IF NOT EXISTS books (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  title TEXT NOT NULL,
  author TEXT NOT NULL DEFAULT '',
  lang TEXT NOT NULL DEFAULT 'en',
  manual INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'wanted',
  candidates TEXT NOT NULL DEFAULT '[]',
  selected TEXT NOT NULL DEFAULT '{}',
  source TEXT NOT NULL DEFAULT '',
  source_key TEXT NOT NULL DEFAULT '',
  path TEXT NOT NULL DEFAULT '',
  error TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
"""


def now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# ---------------------------------------------------------------------------
# HTTP clients


def http_get(url: str, timeout: float = 20.0) -> bytes:
    request = urllib.request.Request(
        url,
        headers={"User-Agent": USER_AGENT, "Accept": "*/*"},
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        data = response.read(8 * 1024 * 1024 + 1)
    if len(data) > 8 * 1024 * 1024:
        raise RuntimeError("response too large")
    return data


def http_download(
    url: str,
    dest: Path,
    expected_bytes: int | None = None,
    timeout: float = 60.0,
) -> int:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    size = 0
    with urllib.request.urlopen(request, timeout=timeout) as response:
        with dest.open("wb") as handle:
            while True:
                chunk = response.read(64 * 1024)
                if not chunk:
                    break
                size += len(chunk)
                if size > MAX_DOWNLOAD_BYTES:
                    raise RuntimeError(f"download exceeds {MAX_DOWNLOAD_BYTES} bytes")
                handle.write(chunk)
    if expected_bytes and size != expected_bytes:
        raise RuntimeError(f"size mismatch: got {size} bytes, expected {expected_bytes}")
    if size == 0:
        raise RuntimeError("empty download")
    return size


# ---------------------------------------------------------------------------
# Matching


def norm(text: str) -> str:
    text = unicodedata.normalize("NFKD", text or "")
    text = "".join(ch for ch in text if not unicodedata.combining(ch))
    text = text.casefold()
    cleaned = "".join(ch if ch.isalnum() else " " for ch in text)
    return " ".join(cleaned.split())


def title_core(title: str) -> str:
    text = re.sub(r"[\(\[].*?[\)\]]", " ", title or "")
    text = re.split(r"[;:]|\s[-–—]\s", text, maxsplit=1)[0]
    return norm(text)


def title_score(requested: str, candidate: str) -> float:
    req = norm(requested)
    cand = norm(candidate)
    if not req or not cand:
        return 0.0
    if req == cand:
        return 1.0
    if title_core(requested) == title_core(candidate):
        return 0.95
    if cand.startswith(req) or req.startswith(cand):
        return 0.75
    req_tokens = set(req.split())
    if not req_tokens:
        return 0.0
    overlap = len(req_tokens & set(cand.split())) / len(req_tokens)
    return round(0.6 * overlap, 3)


def author_matches(requested: str, candidate: str) -> bool:
    if not norm(requested):
        return True
    req_tokens = norm(requested).split()
    cand_tokens = set(norm(candidate).split())
    if not req_tokens or not cand_tokens:
        return False
    longest = max(req_tokens, key=len)
    common = set(req_tokens) & cand_tokens
    return longest in cand_tokens and len(common) >= min(2, len(req_tokens))


def language_matches(requested: str, row_lang: str) -> bool:
    req = (requested or "").strip().casefold()
    if not req or req in ("any", "*"):
        return True
    row = (row_lang or "").strip().casefold()
    if not row:
        return True
    row_tokens = set(re.split(r"[,;\s]+", row))
    return (
        req in row_tokens
        or LANGUAGE_NAMES.get(req, req) in row_tokens
        or row == LANGUAGE_NAMES.get(req, req)
    )


def safe_name(text: str, fallback: str, max_chars: int = 100) -> str:
    text = " ".join((text or "").split())
    text = re.sub(r'[\\/:*?"<>|\x00-\x1f\x7f]', "-", text)
    text = text.strip(" .")
    while len(text) > max_chars or len(text.encode("utf-8")) > 200:
        if len(text) <= 1:
            break
        text = text[:-1].rstrip(" .")
    return text or fallback


def score_candidates(
    candidates: list[dict], title: str, author: str
) -> list[dict]:
    scored = []
    for cand in candidates:
        scored.append(
            {
                **cand,
                "title_score": title_score(title, cand.get("title", "")),
                "author_match": author_matches(author, cand.get("author", "")),
            }
        )
    scored.sort(
        key=lambda c: (
            -c["title_score"],
            0 if c["author_match"] else 1,
            SOURCE_RANK.get(c.get("source"), 9),
            FORMAT_RANK.get(c.get("format"), 9),
            0 if c.get("status") == "size_checked" else 1,
            c.get("bytes") or 0,
        )
    )
    return scored


def choose_candidate(scored: list[dict], author: str) -> dict | None:
    has_author = bool(norm(author))
    qualified = [
        c
        for c in scored
        if c["title_score"] >= 0.95
        and (not has_author or c["author_match"])
        and not c.get("bad")
    ]
    if not qualified:
        return None
    qualified.sort(
        key=lambda c: (
            SOURCE_RANK.get(c.get("source"), 9),
            -c["title_score"],
            FORMAT_RANK.get(c.get("format"), 9),
            0 if c.get("status") == "size_checked" else 1,
            c.get("bytes") or 0,
        )
    )
    return qualified[0]


# ---------------------------------------------------------------------------
# Source adapters


def search_gutenberg(title: str, author: str, lang: str) -> list[dict]:
    req_lang = (lang or "").strip().casefold()
    if req_lang not in ("", "en", "english", "any", "*"):
        return []
    query = f"{title} {author}".strip()
    params = {"query": query}
    if req_lang in ("en", "english"):
        params["lang"] = "en"
    url = f"{GUTENBERG}/ebooks/search.opds/?{urllib.parse.urlencode(params)}"
    root = ET.fromstring(http_get(url))
    results: list[dict] = []
    seen: set[str] = set()
    for entry in root.findall(f"{ATOM}entry"):
        entry_id = entry.findtext(f"{ATOM}id") or ""
        match = re.search(r"/ebooks/(\d+)\.opds", entry_id)
        if not match:
            continue
        pg_id = match.group(1)
        if pg_id in seen:
            continue
        seen.add(pg_id)
        entry_title = " ".join((entry.findtext(f"{ATOM}title") or "").split())
        entry_author = " ".join((entry.findtext(f"{ATOM}content") or "").split())
        if not entry_title:
            continue
        results.append(
            {
                "source": "gutenberg",
                "key": f"gutenberg:{pg_id}",
                "title": entry_title,
                "author": entry_author,
                "year": "",
                "lang": "en",
                "format": "epub",
                "bytes": 0,
                "status": "available",
            }
        )
    return results


def gutenberg_epub_url(pg_id: str) -> str:
    detail = f"{GUTENBERG}/ebooks/{pg_id}.opds"
    root = ET.fromstring(http_get(detail))
    best: tuple[int, str] | None = None
    for entry in root.findall(f"{ATOM}entry"):
        for link in entry.findall(f"{ATOM}link"):
            rel = link.get("rel") or ""
            link_type = link.get("type") or ""
            href = link.get("href") or ""
            if link_type != "application/epub+zip" or "acquisition" not in rel:
                continue
            if not href.startswith(GUTENBERG + "/"):
                continue
            if ".epub3.images" in href:
                rank = 4
            elif ".epub.images" in href:
                rank = 3
            elif ".epub3.noimages" in href:
                rank = 2
            elif ".epub.noimages" in href:
                rank = 1
            else:
                rank = 0
            if best is None or rank > best[0]:
                best = (rank, href)
    if best is None:
        raise RuntimeError(f"no EPUB download link for Gutenberg #{pg_id}")
    return best[1]


def search_manyarchives(title: str, author: str, lang: str) -> list[dict]:
    queries = [f"{title} {author}".strip()]
    if author.strip():
        queries.append(title.strip())
    rows: list[dict] = []
    for query in queries:
        url = f"{MANYARCHIVES}/find?group=books&q={urllib.parse.quote(query.lower())}&offset=0"
        payload = json.loads(http_get(url))
        rows = payload.get("rows") or []
        if rows:
            break
    results: list[dict] = []
    for row in rows[:20]:
        key = str(row.get("key") or "")
        fmt = str(row.get("format") or "").casefold()
        if fmt not in FORMAT_RANK:
            continue
        if not re.fullmatch(r"[A-Za-z0-9:._-]+", key):
            continue
        try:
            size = int(row.get("bytes") or 0)
        except (TypeError, ValueError):
            continue
        if size <= 0 or size > MAX_DOWNLOAD_BYTES:
            continue
        if not language_matches(lang, row.get("lang")):
            continue
        results.append(
            {
                "source": "libgen",
                "key": key,
                "title": str(row.get("title") or "").strip(),
                "author": str(row.get("author") or "").strip(),
                "year": str(row.get("year") or "").strip(),
                "lang": str(row.get("lang") or "").strip(),
                "format": fmt,
                "bytes": size,
                "status": str(row.get("status") or "").strip(),
            }
        )
    return results


# ---------------------------------------------------------------------------
# Import


def verify_file(path: Path, ext: str) -> None:
    if ext == "epub":
        with path.open("rb") as handle:
            head = handle.read(2)
        if head != b"PK":
            raise RuntimeError("not an EPUB file (bad signature)")
        try:
            with zipfile.ZipFile(path) as archive:
                names = set(archive.namelist())
                if "META-INF/container.xml" not in names:
                    raise RuntimeError("EPUB missing META-INF/container.xml")
                if "mimetype" in names:
                    mimetype = archive.read("mimetype").decode("ascii", "ignore").strip()
                    if mimetype and mimetype != "application/epub+zip":
                        raise RuntimeError(f"unexpected EPUB mimetype {mimetype!r}")
        except zipfile.BadZipFile as exc:
            raise RuntimeError(f"invalid EPUB archive: {exc}") from exc
    elif ext == "pdf":
        with path.open("rb") as handle:
            head = handle.read(5)
        if head != b"%PDF-":
            raise RuntimeError("not a PDF file (bad signature)")
    else:
        raise RuntimeError(f"unsupported format {ext!r}")


def target_path(book: dict, cand: dict, ext: str) -> tuple[Path, str]:
    author_dir = safe_name(
        cand.get("author") or book.get("author"), "Unknown Author", 80
    )
    title_name = safe_name(cand.get("title") or book["title"], "Untitled", 100)
    year_digits = re.sub(r"\D", "", str(cand.get("year") or ""))
    if len(year_digits) >= 4:
        folder = safe_name(f"{title_name} ({year_digits[:4]})", "Untitled", 120)
    else:
        folder = title_name
    target_dir = LIBRARY_DIR / author_dir / folder
    target = target_dir / f"{title_name}.{ext}"
    rel = target.relative_to(LIBRARY_DIR).as_posix()
    return target, rel


def import_candidate(book: dict, cand: dict) -> str:
    source = cand.get("source")
    key = cand.get("key") or ""
    if not key:
        raise RuntimeError("candidate has no key")

    with closing(db()) as conn:
        existing = conn.execute(
            "SELECT path FROM books WHERE source_key = ? AND status = 'imported' "
            "AND path != '' AND id != ? LIMIT 1",
            (key, book["id"]),
        ).fetchone()
    if existing and (LIBRARY_DIR / existing["path"]).is_file():
        return existing["path"]

    if source == "gutenberg":
        if not key.startswith("gutenberg:"):
            raise RuntimeError("bad Gutenberg key")
        pg_id = key.split(":", 1)[1]
        if not pg_id.isdigit():
            raise RuntimeError("bad Gutenberg id")
        url = gutenberg_epub_url(pg_id)
        ext = "epub"
        expected = None
    elif source == "libgen":
        url = f"{MANYARCHIVES}/download/{urllib.parse.quote(key, safe='')}"
        ext = cand.get("format") or ""
        if ext not in ("epub", "pdf"):
            raise RuntimeError(f"unsupported format {ext!r}")
        expected = int(cand.get("bytes") or 0) or None
    else:
        raise RuntimeError(f"unknown source {source!r}")

    target, rel = target_path(book, cand, ext)
    if target.is_file() and target.stat().st_size > 0:
        return rel

    target.parent.mkdir(parents=True, exist_ok=True)
    part = target.parent / f".{target.name}.part"
    try:
        http_download(url, part, expected)
        verify_file(part, ext)
        os.replace(part, target)
    except Exception:
        try:
            part.unlink(missing_ok=True)
        except OSError:
            pass
        raise
    return rel


# ---------------------------------------------------------------------------
# Database and worker


def db() -> sqlite3.Connection:
    conn = sqlite3.connect(DB_PATH, timeout=10)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA busy_timeout=5000")
    return conn


def init_db() -> None:
    parent = os.path.dirname(DB_PATH)
    if parent:
        os.makedirs(parent, exist_ok=True)
    with closing(db()) as conn, conn:
        conn.execute("PRAGMA journal_mode=WAL")
        conn.executescript(SCHEMA)


def row_to_dict(row: sqlite3.Row) -> dict:
    data = dict(row)
    for field, default in (("candidates", []), ("selected", {})):
        try:
            data[field] = json.loads(data.get(field) or ("null"))
        except (TypeError, ValueError):
            data[field] = default
        if data[field] is None:
            data[field] = default
    return data


def get_book(book_id: int) -> dict | None:
    with closing(db()) as conn:
        row = conn.execute("SELECT * FROM books WHERE id = ?", (book_id,)).fetchone()
    return row_to_dict(row) if row else None


def list_books() -> list[dict]:
    with closing(db()) as conn:
        rows = conn.execute("SELECT * FROM books ORDER BY id DESC").fetchall()
    return [row_to_dict(row) for row in rows]


def update_book(book_id: int, **fields) -> None:
    fields["updated_at"] = now()
    assignments = ", ".join(f"{name} = ?" for name in fields)
    with closing(db()) as conn, conn:
        conn.execute(
            f"UPDATE books SET {assignments} WHERE id = ?",
            [*fields.values(), book_id],
        )


def search_book(book: dict) -> None:
    candidates: list[dict] = []
    errors: list[str] = []
    sources = (
        ("gutenberg", search_gutenberg),
        ("manyarchives", search_manyarchives),
    )
    for name, search in sources:
        try:
            candidates.extend(search(book["title"], book["author"], book["lang"]))
        except Exception as exc:  # one source down should not sink the other
            errors.append(f"{name}: {exc}")
    if not candidates and errors:
        update_book(book["id"], status="failed", error="; ".join(errors)[:500])
        return
    scored = score_candidates(candidates, book["title"], book["author"])
    stored = scored[:25]
    chosen = choose_candidate(scored, book["author"])
    if chosen is not None:
        update_book(
            book["id"],
            status="grabbing",
            manual=0,
            selected=json.dumps(chosen, ensure_ascii=False),
            candidates=json.dumps(stored, ensure_ascii=False),
            source=chosen["source"],
            source_key=chosen["key"],
            error="",
        )
    else:
        update_book(
            book["id"],
            status="needs_pick",
            candidates=json.dumps(stored, ensure_ascii=False),
            error="",
        )


def grab_book(book: dict) -> None:
    selected = book.get("selected") or {}
    if not selected or "source" not in selected:
        update_book(book["id"], status="failed", error="no candidate selected")
        return
    try:
        rel_path = import_candidate(book, selected)
    except Exception as exc:
        if not book.get("manual"):
            candidates = book.get("candidates") or []
            for cand in candidates:
                if cand.get("source") == selected.get("source") and cand.get("key") == selected.get("key"):
                    cand["bad"] = True
            fallback = choose_candidate(candidates, book["author"])
            if fallback is not None:
                update_book(
                    book["id"],
                    status="grabbing",
                    manual=0,
                    selected=json.dumps(fallback, ensure_ascii=False),
                    candidates=json.dumps(candidates, ensure_ascii=False),
                    source=fallback.get("source", ""),
                    source_key=fallback.get("key", ""),
                    error="",
                )
                return
            update_book(
                book["id"],
                status="failed",
                candidates=json.dumps(candidates, ensure_ascii=False),
                error=str(exc)[:500],
            )
            return
        update_book(book["id"], status="failed", error=str(exc)[:500])
        return
    update_book(book["id"], status="imported", path=rel_path, error="")


def process_one() -> bool:
    with closing(db()) as conn:
        row = conn.execute(
            "SELECT * FROM books WHERE status IN ('grabbing', 'wanted') "
            "ORDER BY CASE status WHEN 'grabbing' THEN 0 ELSE 1 END, id LIMIT 1"
        ).fetchone()
    if row is None:
        return False
    book = row_to_dict(row)
    if book["status"] == "wanted":
        search_book(book)
    else:
        grab_book(book)
    return True


def worker_loop() -> None:
    while True:
        try:
            worked = process_one()
        except Exception:
            traceback.print_exc()
            worked = False
        if not worked:
            WAKE.wait(2.0)
            WAKE.clear()


# ---------------------------------------------------------------------------
# Web UI and JSON API


HTML_PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>bookarr</title>
<style>
  :root { color-scheme: light dark; --muted: #777; --line: #8884; --err: #c33; }
  body { font: 15px/1.45 system-ui, sans-serif; max-width: 1000px; margin: 0 auto; padding: 1.5rem; }
  h1 { margin: 0 0 1rem; font-size: 1.6rem; }
  form { display: flex; gap: .5rem; flex-wrap: wrap; margin-bottom: 1.5rem; }
  input { padding: .45rem .6rem; font: inherit; }
  input[name=title] { flex: 2 1 16rem; }
  input[name=author] { flex: 1 1 10rem; }
  input[name=lang] { width: 4rem; }
  button { font: inherit; padding: .35rem .7rem; cursor: pointer; }
  table { width: 100%; border-collapse: collapse; }
  th, td { text-align: left; vertical-align: top; padding: .55rem .4rem; border-bottom: 1px solid var(--line); }
  .strong { font-weight: 600; }
  .muted { color: var(--muted); font-size: .9em; }
  .mono { font-family: ui-monospace, monospace; font-size: .85em; word-break: break-all; }
  .err { color: var(--err); font-size: .9em; }
  .cand { display: flex; gap: .5rem; align-items: baseline; justify-content: space-between; margin: .25rem 0; font-size: .9em; }
  .cand-text { flex: 1; }
  td.actions button { margin-right: .3rem; }
</style>
</head>
<body>
<h1>bookarr</h1>
<form id="form">
  <input name="title" placeholder="Title" required maxlength="300">
  <input name="author" placeholder="Author (optional)" maxlength="200">
  <input name="lang" value="en" title="Language code, or any" maxlength="20">
  <button type="submit">Request</button>
</form>
<table>
  <thead><tr><th>#</th><th>Book</th><th>Status</th><th>Details</th><th></th></tr></thead>
  <tbody id="books"></tbody>
</table>
<script>
const $ = (sel) => document.querySelector(sel);
function el(tag, text, className) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (className) node.className = className;
  return node;
}
async function api(path, body) {
  const options = body === undefined ? {} : {
    method: "POST",
    headers: {"Content-Type": "application/json"},
    body: JSON.stringify(body),
  };
  const response = await fetch(path, options);
  const data = await response.json();
  if (!response.ok) throw new Error(data.error || response.statusText);
  return data;
}
async function act(id, action, body) {
  try {
    await api(`/api/books/${id}/${action}`, body || {});
    await load();
  } catch (err) {
    alert(err.message);
  }
}
function renderBook(book) {
  const tr = document.createElement("tr");
  tr.append(el("td", String(book.id)));
  const info = el("td");
  info.append(
    el("div", book.title, "strong"),
    el("div", `${book.author || "Unknown author"} · ${book.lang}`, "muted"),
  );
  tr.append(info);
  tr.append(el("td", book.status));
  const details = el("td");
  if (book.status === "imported") details.append(el("div", book.path, "mono"));
  if (book.status === "failed") details.append(el("div", book.error, "err"));
  if (book.status === "needs_pick") {
    if (!book.candidates.length) {
      details.append(el("div", "No matches. Retry with a different title or author.", "muted"));
    }
    for (const [index, cand] of book.candidates.entries()) {
      const row = el("div", undefined, "cand");
      const year = cand.year ? ` · ${cand.year}` : "";
      const author = cand.author ? ` — ${cand.author}` : "";
      row.append(el("span", `${cand.source} · ${cand.format}${year} · ${cand.title}${author}`, "cand-text"));
      const grab = el("button", "Grab");
      grab.onclick = () => act(book.id, "grab", {index});
      row.append(grab);
      details.append(row);
    }
  }
  tr.append(details);
  const actions = el("td", undefined, "actions");
  if (book.status === "needs_pick" || book.status === "failed") {
    const retry = el("button", "Retry");
    retry.onclick = () => act(book.id, "retry");
    actions.append(retry);
  }
  const remove = el("button", "Delete");
  remove.onclick = () => {
    if (confirm(`Remove request "${book.title}" from the queue?`)) act(book.id, "delete");
  };
  actions.append(remove);
  tr.append(actions);
  return tr;
}
async function load() {
  const data = await api("/api/books");
  const body = $("#books");
  body.replaceChildren(...data.books.map(renderBook));
}
$("#form").onsubmit = async (event) => {
  event.preventDefault();
  const form = event.target;
  const fields = form.elements;
  try {
    await api("/api/books", {
      title: fields["title"].value,
      author: fields["author"].value,
      lang: fields["lang"].value || "en",
    });
    fields["title"].value = "";
    fields["author"].value = "";
    fields["lang"].value = "en";
    await load();
  } catch (err) {
    alert(err.message);
  }
};
load().catch((err) => console.error(err));
setInterval(() => { if (!document.hidden) load().catch(() => {}); }, 3000);
</script>
</body>
</html>
"""


class Handler(BaseHTTPRequestHandler):
    server_version = "bookarr/0.1"

    def log_message(self, fmt: str, *args) -> None:
        sys.stderr.write(f"{self.log_date_time_string()} {fmt % args}\n")

    def send_json(self, status: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def read_json(self) -> dict:
        length = int(self.headers.get("Content-Length") or 0)
        if length > 64 * 1024:
            raise ValueError("request body too large")
        if length == 0:
            return {}
        raw = self.rfile.read(length)
        try:
            data = json.loads(raw)
        except ValueError as exc:
            raise ValueError("invalid JSON body") from exc
        if not isinstance(data, dict):
            raise ValueError("JSON body must be an object")
        return data

    def do_GET(self) -> None:
        path = urllib.parse.urlparse(self.path).path
        if path == "/":
            body = HTML_PAGE.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == "/api/books":
            self.send_json(200, {"books": list_books()})
            return
        if path == "/healthz":
            self.send_json(200, {"ok": True})
            return
        self.send_json(404, {"error": "not found"})

    def do_POST(self) -> None:
        path = urllib.parse.urlparse(self.path).path
        try:
            body = self.read_json()
        except ValueError as exc:
            self.send_json(400, {"error": str(exc)})
            return

        if path == "/api/books":
            title = str(body.get("title") or "").strip()
            author = str(body.get("author") or "").strip()
            lang = str(body.get("lang") or "en").strip() or "en"
            if not title:
                self.send_json(400, {"error": "title is required"})
                return
            if len(title) > 300 or len(author) > 200 or len(lang) > 20:
                self.send_json(400, {"error": "field too long"})
                return
            stamp = now()
            with closing(db()) as conn, conn:
                cursor = conn.execute(
                    "INSERT INTO books (title, author, lang, created_at, updated_at) "
                    "VALUES (?, ?, ?, ?, ?)",
                    (title, author, lang, stamp, stamp),
                )
                book_id = cursor.lastrowid
            WAKE.set()
            self.send_json(201, {"book": get_book(book_id)})
            return

        match = re.fullmatch(r"/api/books/(\d+)/(grab|retry|delete)", path)
        if not match:
            self.send_json(404, {"error": "not found"})
            return
        book_id = int(match.group(1))
        action = match.group(2)
        book = get_book(book_id)
        if book is None:
            self.send_json(404, {"error": "book not found"})
            return

        if action == "grab":
            index = body.get("index")
            if isinstance(index, bool) or not isinstance(index, int):
                self.send_json(400, {"error": "index must be an integer"})
                return
            candidates = book.get("candidates") or []
            if index < 0 or index >= len(candidates):
                self.send_json(400, {"error": "candidate index out of range"})
                return
            chosen = candidates[index]
            update_book(
                book_id,
                status="grabbing",
                manual=1,
                selected=json.dumps(chosen, ensure_ascii=False),
                source=chosen.get("source", ""),
                source_key=chosen.get("key", ""),
                error="",
            )
            WAKE.set()
            self.send_json(200, {"book": get_book(book_id)})
        elif action == "retry":
            update_book(
                book_id,
                status="wanted",
                manual=0,
                candidates="[]",
                selected="{}",
                source="",
                source_key="",
                path="",
                error="",
            )
            WAKE.set()
            self.send_json(200, {"book": get_book(book_id)})
        else:
            with closing(db()) as conn, conn:
                conn.execute("DELETE FROM books WHERE id = ?", (book_id,))
            self.send_json(200, {"ok": True})


def main() -> None:
    init_db()
    threading.Thread(target=worker_loop, daemon=True).start()
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"bookarr listening on http://{HOST}:{PORT}", file=sys.stderr, flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
