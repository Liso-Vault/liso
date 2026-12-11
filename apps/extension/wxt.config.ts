// SPDX-License-Identifier: AGPL-3.0-only
import { fileURLToPath } from "node:url";
import { defineConfig, type UserConfig } from "wxt";
import { giftCodesForBrowser } from "./src/lib/features.ts";

const pkg = (rel: string) => fileURLToPath(new URL(rel, import.meta.url));

/** The default Liso Cloud API (PLAN §3). Self-hosted servers are granted at runtime. */
export const LISO_CLOUD_ORIGIN = "https://api.lisovault.com";

/**
 * Strict CSP for extension pages. `'wasm-unsafe-eval'` is required by libsodium's WASM
 * (PLAN §5.6); nothing else may run but our own bundled scripts. `connect-src` allows https/wss
 * (Liso Cloud or any self-hosted server) and plain http/ws only on loopback for local dev servers.
 */
const CSP = [
  "default-src 'self'",
  "script-src 'self' 'wasm-unsafe-eval'",
  "object-src 'none'",
  "base-uri 'none'",
  "form-action 'none'",
  "frame-ancestors https: http:",
  "img-src 'self' data:",
  "style-src 'self'",
  "connect-src 'self' https: wss: http://localhost:* http://127.0.0.1:* ws://localhost:* ws://127.0.0.1:*",
].join("; ");

export default defineConfig({
  srcDir: "src",
  // Explicit imports only. `imports: false` still runs WXT's unimport transform, which would
  // inject `wxt/utils/storage` into workspace sources that use a `storage` identifier (sync-ts),
  // so the transform is pointed at no files instead. `include` is read by the unimport Vite
  // plugin WXT creates from these options, but is missing from WXT's type.
  imports: {
    eslintrc: { enabled: false },
    include: [/\.wxt-auto-imports-disabled$/],
  } as NonNullable<Exclude<UserConfig["imports"], false>>,
  manifestVersion: 3,
  manifest: ({ browser }) => {
    const firefox = browser === "firefox";
    const safari = browser === "safari";
    return {
      name: "__MSG_extStoreName__",
      // Literal brand name: Opera's validator enforces the 12-char short_name limit before expanding __MSG_*__ placeholders.
      short_name: "Liso",
      description: "__MSG_extDescription__",
      default_locale: "en",
      permissions: [
        "storage",
        "alarms",
        "activeTab",
        "contextMenus",
        "clipboardWrite",
        // Lock when the OS locks the screen (chrome.idle "locked"). No install warning.
        "idle",
        ...(firefox || safari ? [] : ["offscreen"]),
      ],
      host_permissions: [`${LISO_CLOUD_ORIGIN}/*`],
      // Asked for at runtime only when the user enables Desktop biometric unlock.
      optional_permissions: ["nativeMessaging"],
      // Asked for at runtime only when the user picks a self-hosted server URL.
      optional_host_permissions: ["https://*/*", "http://localhost/*", "http://127.0.0.1/*"],
      content_security_policy: { extension_pages: CSP },
      web_accessible_resources: [
        {
          resources: ["inline-menu.html"],
          matches: ["https://*/*", "http://*/*"],
          ...(firefox || safari ? {} : { use_dynamic_url: true }),
        },
      ],
      action: { default_title: "__MSG_extName__" },
      commands: {
        "fill-login": {
          suggested_key: { default: "Ctrl+Shift+L", mac: "Command+Shift+L" },
          description: "__MSG_commandFillLogin__",
        },
      },
      ...(firefox
        ? {
            browser_specific_settings: {
              gecko: {
                id: "extension@lisovault.com",
                strict_min_version: "128.0",
                data_collection_permissions: { required: ["none"] },
              },
            },
          }
        : safari
          ? {}
          : { minimum_chrome_version: "116" }),
    };
  },
  vite: ({ browser }) => ({
    define: {
      // Gift code redemption: off in Safari builds (src/lib/features.ts).
      __LISO_GIFT_CODES__: JSON.stringify(
        giftCodesForBrowser(browser, process.env.LISO_GIFT_CODES),
      ),
    },
    resolve: {
      alias: {
        // Build from the workspace sources so the extension never runs a stale `dist/`.
        "@liso/sync-ts": pkg("../../packages/liso-sync-ts/src/index.ts"),
        "@liso/crypto-ts": pkg("../../packages/liso-crypto-ts/src/index.ts"),
      },
    },
    build: {
      sourcemap: false,
      chunkSizeWarningLimit: 2048,
      // Opera's moderators review the code itself and reject minified bundles.
      ...(browser === "opera" ? { minify: false } : {}),
    },
  }),
});
