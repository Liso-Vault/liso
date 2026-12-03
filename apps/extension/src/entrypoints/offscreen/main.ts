// SPDX-License-Identifier: AGPL-3.0-only
// Chrome only: the offscreen document gives the service worker a DOM for clipboard writes.
import { browser } from "wxt/browser";
import { writeWithDom } from "../../background/clipboard-writers.ts";

browser.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  const m = msg as { target?: string; type?: string; text?: unknown };
  if (m?.target !== "offscreen" || sender.id !== browser.runtime.id) return false;
  if (m.type === "clipboard.write" && typeof m.text === "string") {
    writeWithDom(m.text).then(
      () => sendResponse(true),
      () => sendResponse(false),
    );
    return true;
  }
  return false;
});
