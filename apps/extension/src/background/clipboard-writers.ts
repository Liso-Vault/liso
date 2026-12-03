// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Clipboard access from the background. Chrome's service worker has no DOM, so it writes through
 * an offscreen document (reason CLIPBOARD), the only reason this extension uses `offscreen`.
 * Firefox's event page has a DOM and writes directly (`clipboardWrite` permission).
 */
import { browser } from "wxt/browser";
import type { ClipboardWriter } from "../lib/clipboard.ts";
import type { OffscreenMessage } from "../lib/messages.ts";

const OFFSCREEN_PATH = "/offscreen.html";

type OffscreenApi = {
  createDocument(o: { url: string; reasons: string[]; justification: string }): Promise<void>;
};
type ContextsApi = {
  getContexts?: (f: { contextTypes: string[]; documentUrls?: string[] }) => Promise<unknown[]>;
};

let creating: Promise<void> | null = null;

async function ensureOffscreen(): Promise<void> {
  const url = browser.runtime.getURL(OFFSCREEN_PATH);
  const rt = browser.runtime as unknown as ContextsApi;
  const existing = rt.getContexts
    ? await rt.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"], documentUrls: [url] })
    : [];
  if (existing.length) return;
  const off = (browser as unknown as { offscreen?: OffscreenApi }).offscreen;
  if (!off) throw new Error("offscreen API unavailable");
  creating ??= off
    .createDocument({
      url,
      reasons: ["CLIPBOARD"],
      justification: "Copy and auto-clear secrets the user asked to copy.",
    })
    .finally(() => {
      creating = null;
    });
  await creating;
}

export function offscreenClipboard(): ClipboardWriter {
  return {
    async write(text) {
      await ensureOffscreen();
      const msg: OffscreenMessage = { target: "offscreen", type: "clipboard.write", text };
      let ok: unknown;
      try {
        ok = await browser.runtime.sendMessage(msg);
      } catch {
        // Offscreen document module script may still be registering its listener right after creation.
        await new Promise((r) => setTimeout(r, 50));
        ok = await browser.runtime.sendMessage(msg);
      }
      if (ok === false) throw new Error("clipboard_write_failed");
    },
  };
}

/** Writes from a context that has a DOM (Firefox event page, offscreen document). */
export async function writeWithDom(text: string): Promise<void> {
  try {
    await navigator.clipboard.writeText(text);
    return;
  } catch {}
  const ta = document.createElement("textarea");
  ta.value = text;
  ta.setAttribute("readonly", "");
  document.body.append(ta);
  ta.select();
  document.execCommand("copy");
  ta.remove();
}

export function domClipboard(): ClipboardWriter {
  return { write: writeWithDom };
}
