// Finds file paths in what a terminal sends and swaps in paths the session can open.
// Dropping a file on a terminal, or pasting one copied in Finder, types its host path in
// one of two encodings: a bracketed paste, or an OSC 5522 read reply. Everything else,
// pasted images included, passes through untouched.

import { fileURLToPath } from "node:url";

const ESC = 0x1b;
const PASTE_START = Buffer.from("\x1b[200~");
const PASTE_END = Buffer.from("\x1b[201~");
const REPLY_START = Buffer.from("\x1b]5522;");
const BEL = Buffer.from("\x07");
const ST = Buffer.from("\x1b\\");
// Longer pastes are prose or data, not file names. This also bounds what is held back.
const MAX_PASTE = 256 * 1024;
const REPLY_CHUNK = 4096;

// Splits text into words as a shell would; null when a quote is left open.
function shellWords(text) {
  const words = [];
  let word = null;
  let quote = "";
  for (let i = 0; i < text.length; i++) {
    const char = text[i];
    if (quote) {
      if (char === quote) quote = "";
      else if (char === "\\" && quote === '"' && /["\\$`]/.test(text[i + 1] ?? "")) word += text[++i];
      else word += char;
    } else if (/[ \t\r\n]/.test(char)) {
      if (word !== null) words.push(word);
      word = null;
    } else if (char === "'" || char === '"') {
      quote = char;
      word ??= "";
    } else if (char === "\\" && i + 1 < text.length) {
      word = (word ?? "") + text[++i];
    } else {
      word = (word ?? "") + char;
    }
  }
  if (quote) return null;
  if (word !== null) words.push(word);
  return words;
}

function toPath(word) {
  if (!word.startsWith("file://")) return word;
  try {
    return fileURLToPath(word);
  } catch {
    return word;
  }
}

// The absolute paths a paste consists of, or null when any part of it is something else.
export function pastedPaths(text, exists) {
  const trimmed = text.trim();
  if (!/^['"]?(\/|file:\/\/)/.test(trimmed)) return null;
  // Some terminals send a single path without escaping its spaces.
  for (const words of [shellWords(trimmed), [trimmed]]) {
    const paths = words?.map(toPath);
    if (paths?.every((path) => path.startsWith("/") && exists(path))) return paths;
  }
  return null;
}

export function escapePath(path) {
  return path.replace(/[\\ \t'"()[\]{}&;<>|?*!$`]/g, "\\$&");
}

function parseReply(sequence) {
  const end = sequence.at(-1) === BEL[0] ? BEL : ST;
  const body = sequence.toString("latin1", REPLY_START.length, sequence.length - end.length);
  const split = body.indexOf(";");
  const head = split === -1 ? body : body.slice(0, split);
  const fields = new Map(head.split(":").map((field) => field.split(/=(.*)/s, 2)));
  const mime = Buffer.from(fields.get("mime") ?? "", "base64").toString();
  return { head, end, mime, status: fields.get("status"), payload: split === -1 ? "" : body.slice(split + 1) };
}

export class PasteFilter {
  #translate;
  #pending = Buffer.alloc(0);
  // Whether the paste being read holds files, by the types its terminal listed.
  #files = false;
  #reply = null;

  // `translate(text, { files })` returns the text to deliver instead, or null to keep it.
  constructor(translate) {
    this.#translate = translate;
  }

  // True when input ends in what may be the start of a paste, or just the Escape key.
  get undecided() {
    return this.#pending.length > 0 && this.#pending.length < PASTE_START.length;
  }

  flush() {
    const held = this.#pending;
    this.#pending = Buffer.alloc(0);
    return held;
  }

  push(chunk) {
    const input = this.#pending.length > 0 ? Buffer.concat([this.#pending, chunk]) : chunk;
    this.#pending = Buffer.alloc(0);
    const out = [];
    let sent = 0;
    let at = input.indexOf(ESC);
    while (at !== -1) {
      const rest = input.subarray(at);
      const start = [PASTE_START, REPLY_START].find((marker) =>
        marker.subarray(0, rest.length).equals(rest.subarray(0, marker.length)),
      );
      if (!start) {
        at = input.indexOf(ESC, at + 1);
        continue;
      }
      const length = rest.length < start.length ? -1 : this.#sequenceLength(rest, start);
      if (length === -1) {
        if (rest.length > MAX_PASTE) break;
        out.push(input.subarray(sent, at));
        this.#pending = Buffer.from(rest);
        return Buffer.concat(out);
      }
      const sequence = rest.subarray(0, length);
      out.push(input.subarray(sent, at), start === PASTE_START ? this.#paste(sequence) : this.#packet(sequence));
      sent = at + length;
      at = input.indexOf(ESC, sent);
    }
    if (sent === 0) return input;
    out.push(input.subarray(sent));
    return Buffer.concat(out);
  }

  #sequenceLength(rest, start) {
    const ends = start === PASTE_START ? [PASTE_END] : [BEL, ST];
    const lengths = ends
      .map((end) => ({ end, at: rest.indexOf(end, start.length) }))
      .filter(({ at }) => at !== -1)
      .map(({ end, at }) => at + end.length);
    return lengths.length > 0 ? Math.min(...lengths) : -1;
  }

  #paste(sequence) {
    const text = sequence.toString("utf8", PASTE_START.length, sequence.length - PASTE_END.length);
    const translated = this.#translate(text, { files: false });
    return translated === null ? sequence : Buffer.concat([PASTE_START, Buffer.from(translated), PASTE_END]);
  }

  // Text arrives in as many packets as it needs, so it is held until the reply is done.
  #packet(sequence) {
    const { head, end, mime, status, payload } = parseReply(sequence);
    if (status === "DATA" && mime === ".") {
      this.#files = Buffer.from(payload, "base64").toString().split(/\s+/).includes("text/uri-list");
      return sequence;
    }
    if (status === "DATA" && mime === "text/plain") {
      this.#reply ??= { head, end, packets: [], chunks: [], size: 0 };
      const reply = this.#reply;
      reply.size += sequence.length;
      if (reply.size > MAX_PASTE) {
        const held = reply.packets;
        reply.packets = [];
        return Buffer.concat([...held, sequence]);
      }
      reply.packets.push(Buffer.from(sequence));
      reply.chunks.push(Buffer.from(payload, "base64"));
      return Buffer.alloc(0);
    }
    const reply = this.#reply;
    if (!reply) return sequence;
    this.#reply = null;
    if (status !== "DONE" || reply.size > MAX_PASTE) return Buffer.concat([...reply.packets, sequence]);
    const translated = this.#translate(Buffer.concat(reply.chunks).toString(), { files: this.#files });
    if (translated === null) return Buffer.concat([...reply.packets, sequence]);
    const bytes = Buffer.from(translated);
    const out = [];
    for (let at = 0; at < bytes.length; at += REPLY_CHUNK) {
      const data = bytes.toString("base64", at, at + REPLY_CHUNK);
      out.push(REPLY_START, Buffer.from(`${reply.head};${data}`), reply.end);
    }
    return Buffer.concat([...out, sequence]);
  }
}
