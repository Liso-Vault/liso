// SPDX-License-Identifier: AGPL-3.0-only
// storage.session-only key handling, auto-lock and service-worker restarts.
import { MemoryStorage } from "@liso/sync-ts";
import { beforeEach, describe, expect, it } from "vitest";
import { fakeBrowser } from "wxt/testing/fake-browser";
import { BackgroundEngine } from "../src/background/engine.ts";
import { onIdleState } from "../src/background/index.ts";
import { AUTOLOCK_ALARM, CATCHUP_ALARM } from "../src/lib/realtime.ts";
import { saveSettings } from "../src/lib/settings.ts";
import { offlineAccount, offlineVaultFactory, PASSWORD, packs } from "./helpers.ts";

let storage: MemoryStorage;
let now: number;
const clip: string[] = [];

function engine(): BackgroundEngine {
  return new BackgroundEngine({
    clipboard: { write: async (t) => void clip.push(t) },
    openVault: offlineVaultFactory(storage),
    now: () => now,
    packs: packs(),
  });
}

async function sessionBlob(): Promise<{ amk: string; lastActivity: number } | undefined> {
  return (await fakeBrowser.storage.session.get("liso.session"))["liso.session"] as never;
}

beforeEach(async () => {
  storage = new MemoryStorage();
  await offlineAccount(storage);
  now = Date.UTC(2026, 11, 1, 12);
  clip.length = 0;
});

describe("unlock and storage.session", () => {
  it("starts locked; a wrong password is refused", async () => {
    const e = engine();
    await e.init();
    expect((await e.status()).unlocked).toBe(false);
    await expect(e.unlock("nope")).rejects.toMatchObject({ code: "wrong_password" });
    expect(await sessionBlob()).toBeUndefined();
  });

  it("keeps the AMK only in storage.session (never storage.local or the vault store)", async () => {
    const e = engine();
    await e.init();
    await e.unlock(PASSWORD);
    const blob = await sessionBlob();
    expect(blob?.amk).toMatch(/^[A-Za-z0-9_-]{43}$/);
    const local = JSON.stringify(await fakeBrowser.storage.local.get(null));
    expect(local).not.toContain(blob?.amk as string);
    const meta = JSON.stringify(await storage.getMeta("account"));
    expect(meta).not.toContain(blob?.amk as string);
    for (const v of await storage.listVaults())
      expect(JSON.stringify(v)).not.toContain(blob?.amk as string);
  });

  it("resumes after a worker restart without the password, from storage.session", async () => {
    const a = engine();
    await a.init();
    await a.unlock(PASSWORD);
    const b = engine(); // a restarted service worker / event page
    await b.init();
    expect((await b.status()).unlocked).toBe(true);
  });

  it("lock wipes the keys and the session copy", async () => {
    const e = engine();
    await e.init();
    await e.unlock(PASSWORD);
    await e.lock();
    expect(e.current.isUnlocked).toBe(false);
    expect(await sessionBlob()).toBeUndefined();
    const b = engine();
    await b.init();
    expect((await b.status()).unlocked).toBe(false);
  });
});

describe("auto-lock", () => {
  it("schedules an alarm at the deadline and locks when it fires after inactivity", async () => {
    const e = engine();
    await e.init();
    await e.unlock(PASSWORD);
    const alarm = await fakeBrowser.alarms.get(AUTOLOCK_ALARM);
    expect(alarm?.scheduledTime).toBe(now + 15 * 60_000);
    now += 16 * 60_000;
    await e.handleAlarm(AUTOLOCK_ALARM);
    expect(e.current.isUnlocked).toBe(false);
    expect(await sessionBlob()).toBeUndefined();
  });

  it("activity pushes the deadline out", async () => {
    const e = engine();
    await e.init();
    await e.unlock(PASSWORD);
    now += 10 * 60_000;
    await e.activity();
    now += 10 * 60_000;
    await e.handleAlarm(AUTOLOCK_ALARM);
    expect(e.current.isUnlocked).toBe(true);
    expect((await fakeBrowser.alarms.get(AUTOLOCK_ALARM))?.scheduledTime).toBe(
      now - 10 * 60_000 + 15 * 60_000,
    );
  });

  it("an expired session is not resumed by a restarted worker", async () => {
    const a = engine();
    await a.init();
    await a.unlock(PASSWORD);
    now += 15 * 60_000 + 1;
    const b = engine();
    await b.init();
    expect((await b.status()).unlocked).toBe(false);
    expect(await sessionBlob()).toBeUndefined();
  });

  it("autoLockMinutes = 0 keeps the vault unlocked until the browser closes", async () => {
    await saveSettings({ autoLockMinutes: 0 });
    const e = engine();
    await e.init();
    await e.unlock(PASSWORD);
    expect(await fakeBrowser.alarms.get(AUTOLOCK_ALARM)).toBeUndefined();
    now += 24 * 3600_000;
    await e.handleAlarm(AUTOLOCK_ALARM);
    expect(e.current.isUnlocked).toBe(true);
  });

  it("registers the 1-minute catch-up alarm on start", async () => {
    const e = engine();
    await e.init();
    expect((await fakeBrowser.alarms.get(CATCHUP_ALARM))?.periodInMinutes).toBe(1);
  });
});

describe("clipboard auto-clear", () => {
  it("clears after the configured delay, and only the latest copy", async () => {
    await saveSettings({ clipboardClearSeconds: 30 });
    const e = engine();
    await e.init();
    await e.copyText("first");
    now += 20_000;
    await e.copyText("second");
    now += 15_000; // first deadline passed, second not yet
    expect(await e.clipboard.clearIfDue()).toBe(false);
    now += 20_000;
    expect(await e.clipboard.clearIfDue()).toBe(true);
    expect(clip).toEqual(["first", "second", ""]);
  });

  it("never clears when set to 0", async () => {
    await saveSettings({ clipboardClearSeconds: 0 });
    const e = engine();
    await e.init();
    await e.copyText("keep");
    now += 3600_000;
    expect(await e.clipboard.clearIfDue()).toBe(false);
  });
});

describe("OS lock (audit E2b)", () => {
  it("locks when the OS reports the screen locked, not when merely idle", async () => {
    const e = engine();
    await e.init();
    await e.unlock(PASSWORD);
    await onIdleState(e, "idle");
    expect((await e.status()).unlocked).toBe(true);
    await onIdleState(e, "locked");
    expect((await e.status()).unlocked).toBe(false);
  });
});
