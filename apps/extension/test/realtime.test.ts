// SPDX-License-Identifier: AGPL-3.0-only
// Realtime policy: socket only while unlocked and active, alarm catch-up otherwise, keepalive.
import { MemoryStorage } from "@liso/sync-ts";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { BackgroundEngine } from "../src/background/engine.ts";
import {
  ACTIVE_WINDOW_MS,
  CATCHUP_ALARM,
  KeepAlive,
  shouldCatchUp,
  wantSocket,
} from "../src/lib/realtime.ts";
import { offlineAccount, offlineVaultFactory, PASSWORD, packs } from "./helpers.ts";

describe("policy", () => {
  const now = 10_000_000;
  it("wants the socket only while enrolled, unlocked and recently active", () => {
    const s = { enrolled: true, unlocked: true, lastActivity: now - 1000, now };
    expect(wantSocket(s)).toBe(true);
    expect(wantSocket({ ...s, unlocked: false })).toBe(false);
    expect(wantSocket({ ...s, enrolled: false })).toBe(false);
    expect(wantSocket({ ...s, lastActivity: now - ACTIVE_WINDOW_MS })).toBe(false);
  });

  it("catches up on alarms unless a live socket synced recently", () => {
    const base = {
      enrolled: true,
      socketConnected: false,
      syncing: false,
      lastSyncAt: now - 60_000,
      now,
      trigger: "alarm" as const,
    };
    expect(shouldCatchUp(base)).toBe(true);
    expect(shouldCatchUp({ ...base, lastSyncAt: now - 10_000 })).toBe(false);
    expect(shouldCatchUp({ ...base, socketConnected: true })).toBe(false);
    expect(shouldCatchUp({ ...base, socketConnected: true, lastSyncAt: now - 6 * 60_000 })).toBe(
      true,
    );
    expect(shouldCatchUp({ ...base, syncing: true })).toBe(false);
    expect(shouldCatchUp({ ...base, enrolled: false })).toBe(false);
    // Opening the popup always catches up (even right after a sync).
    expect(shouldCatchUp({ ...base, trigger: "popup", lastSyncAt: now - 1 })).toBe(true);
  });
});

describe("KeepAlive", () => {
  beforeEach(() => vi.useFakeTimers());
  afterEach(() => vi.useRealTimers());

  it("pings every 20 s while wanted (Chrome) and stops after", async () => {
    const ping = vi.fn(async () => undefined);
    const k = new KeepAlive(ping, true);
    k.set(true);
    await vi.advanceTimersByTimeAsync(61_000);
    expect(ping).toHaveBeenCalledTimes(3);
    k.set(false);
    await vi.advanceTimersByTimeAsync(60_000);
    expect(ping).toHaveBeenCalledTimes(3);
    expect(k.running).toBe(false);
  });

  it("is a no-op on Firefox event pages", async () => {
    const ping = vi.fn(async () => undefined);
    const k = new KeepAlive(ping, false);
    k.set(true);
    await vi.advanceTimersByTimeAsync(60_000);
    expect(ping).not.toHaveBeenCalled();
  });
});

describe("engine realtime and alarm catch-up", () => {
  let now: number;
  let e: BackgroundEngine;

  beforeEach(async () => {
    const storage = new MemoryStorage();
    await offlineAccount(storage);
    now = Date.UTC(2026, 11, 1);
    e = new BackgroundEngine({
      clipboard: { write: async () => undefined },
      openVault: offlineVaultFactory(storage),
      now: () => now,
      keepAlive: true,
      packs: packs(),
    });
    await e.init();
  });

  afterEach(async () => {
    await e.lock();
  });

  it("opens the socket on unlock, closes it after inactivity, keepalive follows", async () => {
    const start = vi.spyOn(e.current, "startRealtime");
    const stop = vi.spyOn(e.current, "stopRealtime");
    await e.unlock(PASSWORD);
    expect(start).toHaveBeenCalled();
    expect(e.keepAliveRunning).toBe(true);
    now += ACTIVE_WINDOW_MS + 1000;
    await e.handleAlarm(CATCHUP_ALARM);
    expect(stop).toHaveBeenCalled();
    expect(e.keepAliveRunning).toBe(false);
  });

  it("the 1-minute alarm runs a catch-up (also while locked) and throttles", async () => {
    const sync = vi.spyOn(e.current, "syncOnce").mockResolvedValue({ pending: 0 });
    await e.handleAlarm(CATCHUP_ALARM);
    expect(sync).toHaveBeenCalledTimes(1); // locked: ciphertext-only catch-up still runs
    now += 20_000;
    await e.handleAlarm(CATCHUP_ALARM);
    expect(sync).toHaveBeenCalledTimes(1);
    now += 60_000;
    await e.handleAlarm(CATCHUP_ALARM);
    expect(sync).toHaveBeenCalledTimes(2);
    expect(await e.catchUp("popup")).toBe(true);
    expect(sync).toHaveBeenCalledTimes(3);
  });

  it("locking stops the socket", async () => {
    await e.unlock(PASSWORD);
    const stop = vi.spyOn(e.current, "stopRealtime");
    await e.lock();
    expect(stop).toHaveBeenCalled();
    expect(e.keepAliveRunning).toBe(false);
  });
});
