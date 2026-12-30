// Read X/Twitter status links through the fxtwitter JSON API.
//
// x.com serves the read tool a JavaScript shell, and the r.jina.ai fallback
// hits X's login wall. fxtwitter returns the tweet, author, quote, and media
// as JSON that `read` renders directly.

interface XReadAPI {
  on(
    event: "tool_call",
    handler: (
      event: { toolName: string; input: unknown },
      ctx: unknown,
    ) => { input?: Record<string, unknown> } | void,
  ): void;
}

const X_STATUS =
  /^https?:\/\/(?:www\.|mobile\.)?(?:x\.com|twitter\.com|fxtwitter\.com|fixupx\.com)\/(?:([A-Za-z0-9_]+)\/status|i\/web\/status)\/(\d+)((?::[^?]*)?)(?:\?.*)?$/i;

export function xStatusToFx(path: string): string | null {
  const m = X_STATUS.exec(path);
  if (!m) return null;
  const user = m[1] ?? "i";
  const selector = m[3] ?? "";
  return `https://api.fxtwitter.com/${user}/status/${m[2]}${selector}`;
}

export default function xRead(pi: XReadAPI): void {
  pi.on("tool_call", (event) => {
    if (event.toolName !== "read") return;
    const input = event.input as { path?: string } | null;
    if (typeof input?.path !== "string") return;
    const rewritten = xStatusToFx(input.path);
    if (!rewritten) return;
    return { input: { ...input, path: rewritten } };
  });
}
