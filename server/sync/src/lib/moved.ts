import type { AccountMovedNotice } from "@liso/contracts";
import type { Env } from "../env.ts";
import { fail } from "./errors.ts";

/** How long a moved account's notice is kept (crypto-spec §15.10). */
export const MOVED_NOTICE_TTL_MS = 365 * 24 * 60 * 60 * 1000;

/** Saves (or replaces) the tombstone row for a moved account and prunes expired rows. */
export async function saveMovedTombstone(
  env: Env,
  row: {
    accountId: string;
    recoveryAuthPubkey: string;
    pqRecoveryAuthPubkey: string;
    notice: AccountMovedNotice;
    devices: MovedDeviceKey[];
    now: number;
  },
): Promise<void> {
  await env.DB.batch([
    env.DB.prepare("DELETE FROM moved_accounts WHERE expires_at <= ?").bind(row.now),
    env.DB.prepare(
      `INSERT INTO moved_accounts (account_id, recovery_auth_pubkey, pq_recovery_auth_pubkey, notice, devices, created_at, expires_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(account_id) DO UPDATE SET notice = excluded.notice, devices = excluded.devices, created_at = excluded.created_at,
         expires_at = excluded.expires_at, recovery_auth_pubkey = excluded.recovery_auth_pubkey,
         pq_recovery_auth_pubkey = excluded.pq_recovery_auth_pubkey`,
    ).bind(
      row.accountId,
      row.recoveryAuthPubkey,
      row.pqRecoveryAuthPubkey,
      JSON.stringify(row.notice),
      JSON.stringify(row.devices),
      row.now,
      row.now + MOVED_NOTICE_TTL_MS,
    ),
  ]);
}

/** A device key kept with the tombstone so only the account's own devices can read it. */
export interface MovedDeviceKey {
  device_id: string;
  device_pubkey: string;
  pq_device_pubkey: string;
}

/** A kept tombstone: the notice and the keys allowed to read it. */
export interface MovedTombstone {
  notice: AccountMovedNotice;
  devices: MovedDeviceKey[];
}

/**
 * The kept tombstone for an account id or recovery key, or null. Callers reveal the notice only
 * after a signature check against [MovedTombstone.devices] or the recovery key. Tolerates a
 * missing table (a server that skipped migration 0007).
 */
export async function findMovedNotice(
  env: Env,
  by: { accountId: string } | { recoveryAuthPubkey: string; pqRecoveryAuthPubkey: string },
  now: number,
): Promise<MovedTombstone | null> {
  try {
    const row =
      "accountId" in by
        ? await env.DB.prepare(
            "SELECT notice, devices FROM moved_accounts WHERE account_id = ? AND expires_at > ?",
          )
            .bind(by.accountId, now)
            .first<{ notice: string; devices: string }>()
        : await env.DB.prepare(
            "SELECT notice, devices FROM moved_accounts WHERE recovery_auth_pubkey = ? AND pq_recovery_auth_pubkey = ? AND expires_at > ?",
          )
            .bind(by.recoveryAuthPubkey, by.pqRecoveryAuthPubkey, now)
            .first<{ notice: string; devices: string }>();
    if (!row) return null;
    return {
      notice: JSON.parse(row.notice) as AccountMovedNotice,
      devices: JSON.parse(row.devices || "[]") as MovedDeviceKey[],
    };
  } catch {
    return null;
  }
}

/** 409 `account_moved` with the signed notice in `details.notice`. */
export function failMoved(notice: AccountMovedNotice): never {
  fail("account_moved", `this account moved to ${notice.to_server}`, { notice });
}
