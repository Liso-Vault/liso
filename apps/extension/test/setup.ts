// SPDX-License-Identifier: AGPL-3.0-only
// Shared test setup: fake IndexedDB, fake extension APIs (wxt/testing) with the real English
// messages, and a reset before every test.
import "fake-indexeddb/auto";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { ready } from "@liso/crypto-ts";
import { beforeEach } from "vitest";
import { fakeBrowser } from "wxt/testing/fake-browser";

const messages = JSON.parse(
  readFileSync(
    join(dirname(fileURLToPath(import.meta.url)), "../public/_locales/en/messages.json"),
    "utf8",
  ),
) as Record<string, { message: string }>;

export function getMessage(key: string, subs?: string | string[]): string {
  const m = messages[key]?.message;
  if (m === undefined) return "";
  const list = subs === undefined ? [] : Array.isArray(subs) ? subs : [subs];
  return m.replace(/\$(\d)/g, (_, i: string) => list[Number(i) - 1] ?? "");
}

function installStubs() {
  const fb = fakeBrowser as unknown as Record<string, Record<string, unknown>>;
  (fb.i18n as Record<string, unknown>).getMessage = getMessage;
  (fb.i18n as Record<string, unknown>).getUILanguage = () => "en";
  (fb.runtime as Record<string, unknown>).getPlatformInfo = async () => ({ os: "mac" });
  (
    (fb.storage as Record<string, Record<string, unknown>>).session as Record<string, unknown>
  ).setAccessLevel = async () => undefined;
}

await ready();
installStubs();
beforeEach(() => {
  fakeBrowser.reset();
  installStubs();
});
