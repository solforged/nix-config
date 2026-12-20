import { execFile } from "node:child_process";
import { promisify } from "node:util";
import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";

const execFileAsync = promisify(execFile);

async function loadWake(cwd: string): Promise<string | null> {
  if (process.env.MEMO_DISABLE === "1") return null;
  try {
    const { stdout } = await execFileAsync("memo", ["wake", "--cwd", cwd], {
      encoding: "utf8",
      timeout: 5_000,
    });
    const trimmed = stdout.trim();
    return trimmed.length > 0 ? trimmed : null;
  } catch {
    return null;
  }
}

export default function memoryWakeExtension(pi: ExtensionAPI) {
  let cached: string | null | undefined;

  const reset = () => {
    cached = undefined;
  };

  pi.on("session_start", reset);
  pi.on("session_switch", reset);
  pi.on("session_compact", reset);

  pi.on("before_agent_start", async (event, ctx) => {
    // Only inject memory into interactive parent TUI sessions, never subagents.
    if (!ctx.hasUI) return undefined;
    if (cached === undefined) {
      const cwd = (ctx as { cwd?: string }).cwd ?? process.cwd();
      cached = await loadWake(cwd);
    }
    if (!cached) return undefined;
    return {
      systemPrompt: [...event.systemPrompt, cached],
    };
  });
}
