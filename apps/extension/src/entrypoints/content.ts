// SPDX-License-Identifier: AGPL-3.0-only
import { browser } from "wxt/browser";
import { defineContentScript } from "wxt/utils/define-content-script";
import { ContentController } from "../content/main.ts";
import { runtimeTransport } from "../content/transport.ts";

export default defineContentScript({
  // Login forms can be on any site; the script holds no secrets and only fills on request.
  matches: ["https://*/*", "http://*/*"],
  // Same-host iframes may hold the login form; the background refuses cross-origin frames.
  allFrames: true,
  runAt: "document_idle",
  main() {
    const iframeUrl = browser.runtime?.getURL?.("/inline-menu.html");
    new ContentController(
      runtimeTransport(),
      window,
      iframeUrl ? { iframeUrl, iframeOrigins: menuOrigins(iframeUrl) } : {},
    ).start();
  },
});

/**
 * Where the inline menu page can live. Chrome hands content scripts a per-session dynamic URL
 * for web-accessible pages (`use_dynamic_url`), but the loaded document keeps the origin
 * chrome-extension://<extension id>. Firefox and Safari use the URL's own origin.
 */
function menuOrigins(iframeUrl: string): string[] {
  const u = new URL(iframeUrl);
  const out = new Set([u.origin]);
  if (u.protocol === "chrome-extension:" && browser.runtime?.id)
    out.add(`chrome-extension://${browser.runtime.id}`);
  return [...out];
}
