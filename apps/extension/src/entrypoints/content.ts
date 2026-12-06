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
    new ContentController(runtimeTransport(), window, iframeUrl ? { iframeUrl } : {}).start();
  },
});
