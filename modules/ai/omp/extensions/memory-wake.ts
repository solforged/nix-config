import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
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

function loadRecall(cwd: string, sessionId: string, prompt: string): Promise<string | null> {
  if (process.env.MEMO_DISABLE === "1" || prompt.trim().length === 0) {
    return Promise.resolve(null);
  }
  return new Promise(resolve => {
    const child = execFile(
      "memo",
      ["recall", "--cwd", cwd, "--session", sessionId, "-"],
      { encoding: "utf8", timeout: 3_000 },
      (error, stdout) => {
        if (error) {
          resolve(null);
          return;
        }
        const trimmed = stdout.trim();
        resolve(trimmed.length > 0 ? trimmed : null);
      },
    );
    child.stdin?.on("error", () => {});
    child.stdin?.end(prompt, "utf8");
  });
}

export default function memoryWakeExtension(pi: ExtensionAPI) {
  let cached: string | null | undefined;
  let sessionId = randomUUID();

  const reset = () => {
    cached = undefined;
    sessionId = randomUUID();
  };

  pi.on("session_start", reset);
  pi.on("session_switch", reset);
  pi.on("session_compact", reset);
  pi.on("session_clear", reset);

  pi.on("before_agent_start", async (event, ctx) => {
    // Only inject memory into interactive parent TUI sessions, never subagents.
    if (!ctx.hasUI) return undefined;
    const cwd = (ctx as { cwd?: string }).cwd ?? process.cwd();
    if (cached === undefined) {
      cached = await loadWake(cwd);
    }
    const prompt = typeof event.prompt === "string" ? event.prompt : "";
    const recalled = await loadRecall(cwd, sessionId, prompt);

    if (!cached && !recalled) return undefined;
    return {
      ...(cached ? { systemPrompt: [...event.systemPrompt, cached] } : {}),
      ...(recalled
        ? {
            message: {
              customType: "memory-wiki-recall",
              content: recalled,
              display: false,
            },
          }
        : {}),
    };
  });
}
