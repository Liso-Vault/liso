// SPDX-License-Identifier: Apache-2.0
import type { ErrorCode } from "@liso/contracts";

/** An error response from the sync server (`{error: {code, message}}`). Switch on `code`. */
export class LisoApiError extends Error {
  readonly code: ErrorCode | "network" | "bad_response";
  readonly status: number;
  readonly details: unknown;

  constructor(
    code: ErrorCode | "network" | "bad_response",
    status: number,
    message: string,
    details?: unknown,
  ) {
    super(`${code}: ${message}`);
    this.name = "LisoApiError";
    this.code = code;
    this.status = status;
    this.details = details;
  }
}

/** Local engine errors (never sent by the server). */
export type LisoSyncErrorCode =
  | "locked"
  | "not_enrolled"
  | "no_password_slot"
  | "unknown_vault"
  | "no_vault_key"
  | "read_only"
  | "not_found"
  | "pairing_failed"
  | "pairing_mismatch"
  | "device_revoked"
  | "legacy_data_cleared"
  | "device_key_unavailable"
  | "invalid_argument";

export class LisoSyncError extends Error {
  readonly code: LisoSyncErrorCode;

  constructor(code: LisoSyncErrorCode, message?: string) {
    super(message ? `${code}: ${message}` : code);
    this.name = "LisoSyncError";
    this.code = code;
  }
}

export function syncFail(code: LisoSyncErrorCode, message?: string): never {
  throw new LisoSyncError(code, message);
}
