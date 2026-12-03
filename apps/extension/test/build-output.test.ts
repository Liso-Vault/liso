// SPDX-License-Identifier: AGPL-3.0-only
// Checks the BUILT extension (run `pnpm build` first; skipped when .output/ is missing):
// manifests (permissions, CSP), no eval-like code, and the Chrome background bundle actually
// booting in a service-worker-like global (no window/document): libsodium's WASM loads,
// the engine answers `status` and generates a password. This is a Node simulation, not a real
// browser run (browser automation needs explicit permission; see README).
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { createContext, runInContext } from "node:vm";
import * as fakeIdb from "fake-indexeddb";
import { describe, expect, it } from "vitest";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", ".output");
const chromeDir = join(root, "chrome-mv3");
const firefoxDir = join(root, "firefox-mv3");
const safariDir = join(root, "safari-mv3");
const built =
  existsSync(join(chromeDir, "manifest.json")) && existsSync(join(firefoxDir, "manifest.json"));
const safariBuilt = existsSync(join(safariDir, "manifest.json"));

const manifest = (dir: string) => JSON.parse(readFileSync(join(dir, "manifest.json"), "utf8"));

function jsFiles(dir: string): string[] {
  const out: string[] = [];
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    const p = join(dir, e.name);
    if (e.isDirectory()) out.push(...jsFiles(p));
    else if (e.name.endsWith(".js")) out.push(p);
  }
  return out;
}

describe.skipIf(!built)("built extension", () => {
  it("requests only the documented permissions", () => {
    const c = manifest(chromeDir);
    const f = manifest(firefoxDir);
    const base = ["storage", "alarms", "activeTab", "contextMenus", "clipboardWrite", "idle"];
    expect(c.permissions).toEqual([...base, "offscreen"]);
    expect(f.permissions).toEqual(base);
    for (const m of [c, f]) {
      expect(m.manifest_version).toBe(3);
      expect(m.host_permissions).toEqual(["https://api.lisovault.com/*"]);
      expect(m.optional_host_permissions).toEqual([
        "https://*/*",
        "http://localhost/*",
        "http://127.0.0.1/*",
      ]);
      expect(m.commands["fill-login"].suggested_key).toEqual({
        default: "Ctrl+Shift+L",
        mac: "Command+Shift+L",
      });
    }
    expect(c.background).toEqual({ service_worker: "background.js" });
    expect(f.background).toEqual({ scripts: ["background.js"] }); // Firefox event page
    expect(f.browser_specific_settings.gecko.data_collection_permissions).toEqual({
      required: ["none"],
    });
    if (safariBuilt) {
      const s = manifest(safariDir);
      expect(s.manifest_version).toBe(3);
      expect(s.permissions).toEqual(base);
      expect(s.minimum_chrome_version).toBeUndefined();
      expect(s.host_permissions).toEqual(["https://api.lisovault.com/*"]);
      expect(s.content_security_policy.extension_pages).toContain(
        "script-src 'self' 'wasm-unsafe-eval'",
      );
    }
  });

  it("has a strict CSP (wasm-unsafe-eval only) and no eval-like code", () => {
    for (const dir of [chromeDir, firefoxDir]) {
      const csp: string = manifest(dir).content_security_policy.extension_pages;
      expect(csp).toContain("script-src 'self' 'wasm-unsafe-eval'");
      expect(csp).toContain("object-src 'none'");
      expect(csp).not.toMatch(/'unsafe-eval'|'unsafe-inline'|https?:\/\/[^\s;]*\s*;?\s*script/);
      for (const file of jsFiles(dir)) {
        const src = readFileSync(file, "utf8");
        expect(src, file).not.toMatch(/\beval\(|new Function\(|importScripts\(\s*["']https?:/);
      }
    }
  });

  it("keeps libsodium out of the content script", () => {
    const cs = readFileSync(join(chromeDir, "content-scripts/content.js"), "utf8");
    expect(cs).not.toContain("WebAssembly");
    expect(cs.length).toBeLessThan(80_000);
  });

  it("boots the Chrome background bundle in a service-worker-like global (libsodium WASM)", async () => {
    const listeners: ((m: unknown, s: unknown, r: (x: unknown) => void) => boolean | undefined)[] =
      [];
    const area = () => {
      const data: Record<string, unknown> = {};
      return {
        get: async (k: string | null) =>
          k === null ? { ...data } : k in data ? { [k]: data[k] } : {},
        set: async (o: Record<string, unknown>) => void Object.assign(data, o),
        remove: async (k: string) => void delete data[k],
        setAccessLevel: async () => undefined,
      };
    };
    const ev = () => ({ addListener: () => undefined });
    const chrome = {
      runtime: {
        id: "liso-test",
        getURL: (p: string) => `chrome-extension://liso-test/${p.replace(/^\//, "")}`,
        onMessage: { addListener: (fn: (typeof listeners)[number]) => listeners.push(fn) },
        onInstalled: ev(),
        onStartup: ev(),
        sendMessage: async () => undefined,
        getPlatformInfo: async () => ({ os: "mac" }),
      },
      alarms: {
        create: async () => undefined,
        clear: async () => true,
        get: async () => undefined,
        onAlarm: ev(),
      },
      storage: { local: area(), session: area() },
      commands: { onCommand: ev() },
      contextMenus: { onClicked: ev(), create: () => undefined, removeAll: async () => undefined },
      tabs: { query: async () => [] },
      i18n: { getMessage: (k: string) => k },
    };
    // A worker global: no window, no document.
    const g: Record<string, unknown> = {
      chrome,
      crypto: globalThis.crypto,
      WebAssembly,
      TextEncoder,
      TextDecoder,
      URL,
      atob,
      btoa,
      console,
      setTimeout,
      clearTimeout,
      setInterval,
      clearInterval,
      queueMicrotask,
      structuredClone,
      ...fakeIdb,
      indexedDB: new fakeIdb.IDBFactory(),
      navigator: { userAgent: "worker" },
      // ServiceWorkerGlobalScope traits (and deliberately no XMLHttpRequest, as in a real SW).
      location: new URL("chrome-extension://liso-test/background.js"),
      WorkerGlobalScope: class WorkerGlobalScope {},
    };
    g.self = g;
    g.globalThis = g;
    const ctx = createContext(g);
    runInContext(readFileSync(join(chromeDir, "background.js"), "utf8"), ctx, {
      filename: "background.js",
    });
    expect(listeners.length).toBeGreaterThan(0);
    const ask = (msg: unknown) =>
      new Promise((resolve) => {
        listeners[0]?.(
          msg,
          { id: "liso-test", url: "chrome-extension://liso-test/popup.html" },
          resolve,
        );
      });
    const status = (await ask({ type: "status" })) as { ok: boolean; data: { enrolled: boolean } };
    expect(status).toMatchObject({ ok: true, data: { enrolled: false, unlocked: false } });
    const gen = (await ask({ type: "generate" })) as { ok: boolean; data: string };
    expect(gen.ok).toBe(true);
    expect(gen.data).toHaveLength(20);
  });
});
