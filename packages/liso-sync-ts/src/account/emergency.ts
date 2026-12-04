// SPDX-License-Identifier: Apache-2.0
/**
 * Emergency access helpers (SPEC §15.9).
 *
 * Each entry is a v3 shared vault key entry (4593 bytes / 6124 base64url chars), so uploads are
 * batched to `EMERGENCY_KEYS_PER_REQUEST` (100 entries ≈ 612 KiB JSON) to stay comfortably under
 * request size limits.
 */
import type { EmergencyGrantResponse, EmergencyKeyEntry } from "@liso/contracts";
import type { ApiClient } from "../api/client.js";

/** Default batch size when uploading v3 emergency key entries. */
export const EMERGENCY_KEYS_PER_REQUEST = 100;

/** Splits `entries` into chunks of at most `keysPerRequest` (default 100). */
export function batchEmergencyKeys(
  entries: readonly EmergencyKeyEntry[],
  keysPerRequest = EMERGENCY_KEYS_PER_REQUEST,
): EmergencyKeyEntry[][] {
  const batches: EmergencyKeyEntry[][] = [];
  for (let i = 0; i < entries.length; i += keysPerRequest) {
    batches.push(entries.slice(i, i + keysPerRequest));
  }
  return batches;
}

/**
 * Uploads emergency key entries in batches of `keysPerRequest` (default 100).
 * When `confirm` is true, the first batch calls `emergencyConfirm` (even if `entries` is empty);
 * any remaining batches call `emergencyKeys`.
 */
export async function uploadEmergencyKeys(
  api: ApiClient,
  grantId: string,
  entries: readonly EmergencyKeyEntry[],
  opts: { confirm?: boolean; keysPerRequest?: number } = {},
): Promise<EmergencyGrantResponse | null> {
  const batches = batchEmergencyKeys(entries, opts.keysPerRequest ?? EMERGENCY_KEYS_PER_REQUEST);
  if (batches.length === 0) {
    return opts.confirm ? api.emergencyConfirm(grantId, { keys: [] }) : null;
  }
  let last: EmergencyGrantResponse | null = null;
  for (let i = 0; i < batches.length; i++) {
    const batch = batches[i] as EmergencyKeyEntry[];
    last =
      i === 0 && opts.confirm
        ? await api.emergencyConfirm(grantId, { keys: batch })
        : await api.emergencyKeys(grantId, { keys: batch });
  }
  return last;
}
