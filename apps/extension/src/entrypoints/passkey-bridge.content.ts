// SPDX-License-Identifier: AGPL-3.0-only
import { defineContentScript } from "wxt/utils/define-content-script";
import { PasskeyBridge } from "../content/passkey-bridge.ts";
import { runtimeTransport } from "../content/transport.ts";

export default defineContentScript({
  matches: ["https://*/*", "http://localhost/*", "http://127.0.0.1/*"],
  allFrames: true,
  runAt: "document_start",
  main() {
    new PasskeyBridge(runtimeTransport()).start();
  },
});
