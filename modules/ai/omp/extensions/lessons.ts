// Shows what last night's lessons run changed at the start of new interactive sessions. The run
// writes the line to a file because sandboxed sessions can't reach the insights CLI or its state.
import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";

const NOTICE = join(homedir(), ".omp", "agent", "lessons-notice.txt");

async function readNotice(): Promise<string> {
  try {
    return (await readFile(NOTICE, "utf8")).trim();
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return "";
    throw error;
  }
}

export default function lessons(pi: ExtensionAPI) {
  const show = async (ctx: ExtensionContext) => {
    if (!ctx.hasUI) return;
    const notice = await readNotice();
    if (notice) ctx.ui.notify(notice, "info");
  };
  pi.on("session_start", (_event, ctx) => {
    const isNew = !ctx.sessionManager.getBranch().some((entry) => entry.type === "message");
    return isNew ? show(ctx) : undefined;
  });
  pi.on("session_switch", (event, ctx) => (event.reason === "new" ? show(ctx) : undefined));
}
