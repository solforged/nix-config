import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI, ExtensionContext, ExtensionUIContext } from "@oh-my-pi/pi-coding-agent";
import { cleanDraft, correctPhrase, isCommand, readDictionary, remember } from "../dictation/draft.mjs";

// omp's plain-text setter would replace attachment and collapsed paste chips with their labels.
function hasChips(ui: ExtensionUIContext, draft: string) {
  const chips = ["chip.paste", "chip.image", "chip.video", "chip.audio", "chip.secret"] as const;
  return draft.includes("#") && chips.some(chip => draft.includes(`${ui.theme.symbols.symbol(chip)} #`));
}

export function dictationActions(file: string) {
  let undo: { before: string; after: string } | undefined;
  let revision = 0;
  function reset() {
    undo = undefined;
    revision++;
  }

  function edit(transform: (draft: string, ui: ExtensionUIContext) => string | Promise<string | undefined>) {
    return async ({ ui }: ExtensionContext) => {
      const before = ui.getEditorText();
      if (isCommand(before)) return;
      const started = revision;
      let after;
      try {
        after = await transform(before, ui);
      } catch (error) {
        ui.notify(`${file}: ${error instanceof Error ? error.message : String(error)}`, "error");
        return;
      }
      if (after === undefined || after === before) return;
      if (started !== revision || ui.getEditorText() !== before) {
        ui.notify("Draft changed; left it untouched.", "warning");
        return;
      }
      if (hasChips(ui, before) || isCommand(after)) {
        ui.notify("Dictation can't safely replace a draft with attachments or a command.", "warning");
        return;
      }
      ui.setEditorText(after);
      undo = { before, after };
      revision++;
    };
  }

  return {
    reset,
    clean: edit(draft => cleanDraft(draft, readDictionary(file))),
    teach: edit(async (draft, ui) => {
      const heard = (await ui.input("Heard phrase"))?.trim();
      if (!heard) return;
      const intended = (await ui.input("Intended text"))?.trim();
      if (!intended) return;
      const saved = await remember(file, heard, intended, (previous: string) =>
        ui.confirm("Replace dictation entry?", `Change “${heard}” from “${previous}” to “${intended}”?`));
      if (!saved) return;
      ui.notify("Dictation entry saved.", "info");
      return correctPhrase(draft, heard, intended);
    }),
    restore({ ui }: ExtensionContext) {
      const last = undo;
      reset();
      if (!last || ui.getEditorText() !== last.after) {
        ui.notify("No unchanged dictation edit to restore.", "warning");
        return;
      }
      ui.setEditorText(last.before);
    },
  };
}

export default function dictation(pi: ExtensionAPI) {
  const actions = dictationActions(join(homedir(), ".omp", "agent", "dictation.json"));
  pi.on("input", actions.reset);
  pi.on("session_switch", actions.reset);
  pi.on("session_clear", actions.reset);
  pi.registerShortcut("ctrl+alt+v", { description: "Clean dictation in the draft", handler: actions.clean });
  pi.registerShortcut("ctrl+alt+d", { description: "Teach a dictation correction", handler: actions.teach });
  pi.registerShortcut("ctrl+alt+u", { description: "Restore the last dictation edit", handler: actions.restore });
}
