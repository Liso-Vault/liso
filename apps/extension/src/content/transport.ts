// SPDX-License-Identifier: AGPL-3.0-only
import { browser } from "wxt/browser";
import type { ContentRequest, Response, TabMessage } from "../lib/messages.ts";
import type { ContentTransport } from "./main.ts";

/** runtime messaging to the background; only accepts `tab.*` pushes from our own extension. */
export function runtimeTransport(): ContentTransport {
  return {
    async send<T>(req: ContentRequest): Promise<Response<T>> {
      try {
        const r = (await browser.runtime.sendMessage(req)) as Response<T> | undefined;
        return r ?? { ok: false, error: "no_response" };
      } catch {
        return { ok: false, error: "disconnected" };
      }
    },
    onMessage(fn) {
      browser.runtime.onMessage.addListener((msg, sender, sendResponse) => {
        const m = msg as TabMessage;
        if (sender.id !== browser.runtime.id || typeof m?.type !== "string") return;
        if (m.type !== "tab.fill" && m.type !== "tab.generateAndFill") return;
        const r = fn(m);
        if (!r) return;
        // Answer (e.g. "nothing to fill here") so the background can try another frame.
        r.then(sendResponse, () => sendResponse(undefined));
        return true;
      });
    },
  };
}
