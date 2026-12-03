// SPDX-License-Identifier: AGPL-3.0-only
import { defineContentScript } from "wxt/utils/define-content-script";
import { installPasskeyInterceptor } from "../content/passkey-inject.ts";

export default defineContentScript({
  matches: ["https://*/*", "http://localhost/*", "http://127.0.0.1/*"],
  allFrames: true,
  world: "MAIN",
  runAt: "document_start",
  main() {
    installPasskeyInterceptor(window);
  },
});
