// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Device-local passkey slots (SPEC §4.6) and the time of the last master-password use (§4.5).
 * Kept in the extension's own IndexedDB database `liso-passkeys` (extension origin only: content
 * scripts run in the page's origin and cannot open it). Never `storage.sync`, never the server.
 * The slot bytes alone are useless without the authenticator (SPEC §4.6).
 */
import type { PasskeyAttachment, PasskeyInfo } from "../lib/passkeys.ts";

/** The subset of the sync-ts StorageAdapter this store needs. */
export interface MetaStore {
  getMeta<T>(key: string): Promise<T | undefined>;
  setMeta(key: string, value: unknown): Promise<void>;
  deleteMeta(key: string): Promise<void>;
}

const SLOTS_KEY = "passkeys";
const PASSWORD_KEY = "lastPasswordAt";

export interface StoredPasskey {
  /** base64url credential id (also inside the slot). */
  id: string;
  /** base64url SPEC §4.6 PasskeySlot. */
  slot: string;
  rpId: string;
  createdAt: number;
  attachment: PasskeyAttachment;
}

interface SlotsRecord {
  v: 1;
  accountId: string;
  slots: StoredPasskey[];
}

interface PasswordRecord {
  v: 1;
  accountId: string;
  at: number;
}

export class PasskeyStore {
  constructor(private readonly meta: MetaStore) {}

  /** Slots for `accountId` (slots of any other account are ignored). */
  async slots(accountId: string): Promise<StoredPasskey[]> {
    const rec = await this.meta.getMeta<SlotsRecord>(SLOTS_KEY);
    if (rec?.v !== 1 || rec.accountId !== accountId || !Array.isArray(rec.slots)) return [];
    return rec.slots;
  }

  async info(accountId: string, rpIds: readonly string[]): Promise<PasskeyInfo[]> {
    return (await this.slots(accountId))
      .filter((s) => rpIds.includes(s.rpId))
      .map(({ id, createdAt, attachment }) => ({ id, createdAt, attachment }));
  }

  async add(accountId: string, slot: StoredPasskey): Promise<void> {
    const rest = (await this.slots(accountId)).filter((s) => s.id !== slot.id);
    const rec: SlotsRecord = { v: 1, accountId, slots: [...rest, slot] };
    await this.meta.setMeta(SLOTS_KEY, rec);
  }

  async remove(accountId: string, id: string): Promise<boolean> {
    const all = await this.slots(accountId);
    const rest = all.filter((s) => s.id !== id);
    if (rest.length === all.length) return false;
    if (rest.length === 0) await this.meta.deleteMeta(SLOTS_KEY);
    else await this.meta.setMeta(SLOTS_KEY, { v: 1, accountId, slots: rest } satisfies SlotsRecord);
    return true;
  }

  async markPasswordUsed(accountId: string, at: number): Promise<void> {
    await this.meta.setMeta(PASSWORD_KEY, { v: 1, accountId, at } satisfies PasswordRecord);
  }

  async lastPasswordAt(accountId: string): Promise<number | null> {
    const rec = await this.meta.getMeta<PasswordRecord>(PASSWORD_KEY);
    return rec?.v === 1 && rec.accountId === accountId && typeof rec.at === "number"
      ? rec.at
      : null;
  }

  /** Deletes every passkey slot and the last-password time (sign-out, revocation, recovery). */
  async wipe(): Promise<void> {
    await this.meta.deleteMeta(SLOTS_KEY);
    await this.meta.deleteMeta(PASSWORD_KEY);
  }
}
