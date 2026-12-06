// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Hardened local PIN unlock for the browser extension.
 *
 * Security invariants:
 * - Wraps the 32-byte Account Master Key (AMK) using Argon2id (SPEC §3.1 writer floor) +
 *   XChaCha20-Poly1305 with account-bound AAD — no custom crypto.
 * - Default storage is `storage.session` (cleared on browser restart); `storage.local` is used
 *   only when the user explicitly opts out of "require master password on restart".
 * - Hard limit of PIN_MAX_ATTEMPTS (5) consecutive failures with progressive backoff; on the
 *   5th failure the PIN-wrapped key is wiped immediately and the user must unlock with their
 *   Master Password (or Passkey / Desktop).
 * - Subject to the same 14-day master-password freshness check as passkey unlock.
 */
import {
  aeadDecrypt,
  aeadEncrypt,
  assertClientKdfParams,
  decodeKdfParams,
  deriveArgon2idKey,
  encodeKdfParams,
  newKdfParams,
  newNonce,
  ready as sodiumReady,
  utf8,
  wipe,
} from "@liso/crypto-ts";
import { b64, unb64 } from "@liso/sync-ts";
import { browser } from "wxt/browser";

const KEY = "liso.pin";
const AAD_PREFIX = "liso.ext.pin.v1:";

export const PIN_MIN_LENGTH = 4;
export const PIN_MAX_LENGTH = 32;
export const PIN_MAX_ATTEMPTS = 5;
/** Progressive backoff (ms) indexed by failed attempt count (1-based). */
export const PIN_BACKOFF_MS = [0, 0, 1_000, 3_000, 5_000] as const;

export interface PinBlob {
  v: 1;
  accountId: string;
  /** base64url encoded KdfParams (26 bytes). */
  kdf: string;
  /** base64url 24-byte XChaCha20-Poly1305 nonce. */
  nonce: string;
  /** base64url ciphertext || 16-byte Poly1305 tag. */
  ct: string;
  createdAt: number;
  persistAcrossRestart: boolean;
  attempts: number;
  nextAttemptAt: number;
}

export interface PinStatusData {
  enabled: boolean;
  persistAcrossRestart: boolean;
  attemptsLeft: number;
  passwordFresh: boolean;
  /** Remaining backoff in milliseconds (0 when ready). */
  retryAfterMs: number;
}

export function isValidPin(pin: string): boolean {
  return pin.length >= PIN_MIN_LENGTH && pin.length <= PIN_MAX_LENGTH;
}

function pinAad(accountId: string): Uint8Array {
  return utf8(`${AAD_PREFIX}${accountId}`);
}

export async function wrapAmkWithPin(
  accountId: string,
  amk: Uint8Array,
  pin: string,
  opts: { persistAcrossRestart: boolean; now: number; memKib?: number; iterations?: number },
): Promise<PinBlob> {
  await sodiumReady();
  const kdf = newKdfParams({
    ...(opts.memKib !== undefined ? { memKib: opts.memKib } : {}),
    ...(opts.iterations !== undefined ? { iterations: opts.iterations } : {}),
  });
  const kek = deriveArgon2idKey(pin, kdf);
  try {
    const nonce = newNonce();
    const ct = aeadEncrypt(kek, nonce, amk, pinAad(accountId));
    return {
      v: 1,
      accountId,
      kdf: b64(encodeKdfParams(kdf)),
      nonce: b64(nonce),
      ct: b64(ct),
      createdAt: opts.now,
      persistAcrossRestart: opts.persistAcrossRestart,
      attempts: 0,
      nextAttemptAt: 0,
    };
  } finally {
    wipe(kek);
  }
}

export async function unwrapAmkWithPin(blob: PinBlob, pin: string): Promise<Uint8Array> {
  await sodiumReady();
  const kdf = decodeKdfParams(unb64(blob.kdf));
  assertClientKdfParams(kdf);
  const kek = deriveArgon2idKey(pin, kdf);
  try {
    return aeadDecrypt(kek, unb64(blob.nonce), unb64(blob.ct), pinAad(blob.accountId));
  } finally {
    wipe(kek);
  }
}

type StorageArea = {
  get(key: string): Promise<Record<string, unknown>>;
  set(items: Record<string, unknown>): Promise<void>;
  remove(key: string): Promise<void>;
};

function sessionArea(): StorageArea | null {
  return (browser.storage as unknown as { session?: StorageArea }).session ?? null;
}

function localArea(): StorageArea {
  return browser.storage.local as unknown as StorageArea;
}

function isPinBlob(raw: unknown): raw is PinBlob {
  if (!raw || typeof raw !== "object") return false;
  const r = raw as Record<string, unknown>;
  return (
    r.v === 1 &&
    typeof r.accountId === "string" &&
    typeof r.kdf === "string" &&
    typeof r.nonce === "string" &&
    typeof r.ct === "string" &&
    typeof r.attempts === "number" &&
    typeof r.nextAttemptAt === "number"
  );
}

export class PinKeyStore {
  async load(accountId: string): Promise<PinBlob | null> {
    const sess = sessionArea();
    if (sess) {
      const s = (await sess.get(KEY))[KEY];
      if (isPinBlob(s) && s.accountId === accountId) return s;
    }
    const loc = (await localArea().get(KEY))[KEY];
    if (isPinBlob(loc) && loc.accountId === accountId) return loc;
    return null;
  }

  async save(blob: PinBlob): Promise<void> {
    await this.clear();
    if (blob.persistAcrossRestart) {
      await localArea().set({ [KEY]: blob });
    } else {
      const sess = sessionArea();
      if (!sess) throw new Error("storage.session unavailable");
      await sess.set({ [KEY]: blob });
    }
  }

  async clear(): Promise<void> {
    const sess = sessionArea();
    if (sess) await sess.remove(KEY).catch(() => undefined);
    await localArea()
      .remove(KEY)
      .catch(() => undefined);
  }
}
