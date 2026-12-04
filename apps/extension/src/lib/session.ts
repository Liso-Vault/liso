// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Unlocked key material lives ONLY in `storage.session` (memory-only, cleared when the browser
 * closes, restricted to trusted extension contexts) so a restarted Chrome service worker or
 * Firefox event page can resume without asking for the password again. Nothing here ever
 * touches `storage.local` or IndexedDB.
 */
import { b64, unb64 } from "@liso/sync-ts";
import { browser } from "wxt/browser";

const KEY = "liso.session";

export interface SessionBlob {
  v: 1;
  accountId: string;
  /** base64url Account Master Key. */
  amk: string;
  unlockedAt: number;
  lastActivity: number;
}

type SessionArea = {
  get(key: string): Promise<Record<string, unknown>>;
  set(items: Record<string, unknown>): Promise<void>;
  remove(key: string): Promise<void>;
  setAccessLevel?: (o: { accessLevel: string }) => Promise<void>;
};

function sessionArea(): SessionArea {
  const area = (browser.storage as unknown as { session?: SessionArea }).session;
  if (!area) throw new Error("storage.session is unavailable (needs Chrome 102+ / Firefox 115+)");
  return area;
}

/** True when the session is past its auto-lock deadline (`minutes` 0 = never). */
export function isExpired(blob: SessionBlob, now: number, autoLockMinutes: number): boolean {
  if (autoLockMinutes <= 0) return false;
  return now - blob.lastActivity >= autoLockMinutes * 60_000;
}

export function lockDeadline(blob: SessionBlob, autoLockMinutes: number): number | null {
  return autoLockMinutes > 0 ? blob.lastActivity + autoLockMinutes * 60_000 : null;
}

export class SessionKeyStore {
  private lastTouchWrite = 0;

  /**
   * Keeps content scripts away from the session area on Chrome. Firefox never exposes
   * `storage.session` to content scripts and has no `setAccessLevel` (bug 1724754), so this is
   * a no-op there.
   */
  async restrict(): Promise<void> {
    try {
      await sessionArea().setAccessLevel?.({ accessLevel: "TRUSTED_CONTEXTS" });
    } catch {}
  }

  async save(accountId: string, amk: Uint8Array, now: number): Promise<void> {
    const blob: SessionBlob = {
      v: 1,
      accountId,
      amk: b64(amk),
      unlockedAt: now,
      lastActivity: now,
    };
    this.lastTouchWrite = now;
    await sessionArea().set({ [KEY]: blob });
  }

  async load(): Promise<SessionBlob | null> {
    const got = (await sessionArea().get(KEY))[KEY] as SessionBlob | undefined;
    if (got?.v !== 1 || typeof got.amk !== "string") return null;
    return got;
  }

  /** The AMK bytes of a loaded blob (caller owns and wipes them). */
  static amkOf(blob: SessionBlob): Uint8Array {
    return unb64(blob.amk);
  }

  /** Records activity; writes at most every `minIntervalMs` to spare storage churn. */
  async touch(now: number, minIntervalMs = 10_000): Promise<SessionBlob | null> {
    const blob = await this.load();
    if (!blob) return null;
    if (now - this.lastTouchWrite < minIntervalMs && now - blob.lastActivity < minIntervalMs)
      return blob;
    const next = { ...blob, lastActivity: now };
    this.lastTouchWrite = now;
    await sessionArea().set({ [KEY]: next });
    return next;
  }

  async clear(): Promise<void> {
    await sessionArea().remove(KEY);
  }
}
