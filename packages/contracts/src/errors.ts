import { z } from "zod";
import { def } from "./registry.ts";

/** Typed error codes. Clients switch on `code`, never on `message`. */
export const ErrorCode = def(
  "ErrorCode",
  z.enum([
    "bad_request",
    "validation_failed",
    "payload_too_large",
    "unauthorized",
    "token_expired",
    "invalid_signature",
    "challenge_invalid",
    "forbidden",
    "device_revoked",
    "not_found",
    "conflict",
    "rev_conflict",
    "stale_key_epoch",
    "account_exists",
    "device_exists",
    "registration_closed",
    "invalid_setup_code",
    "invalid_invite_code",
    "owner_transfer_required",
    "quota_exceeded",
    "rate_limited",
    "client_outdated",
    "files_disabled",
    "upload_incomplete",
    "pairing_expired",
    "pairing_closed",
    "server_misconfigured",
    "account_moved",
    "internal",
  ]),
);
export type ErrorCode = z.infer<typeof ErrorCode>;

/** HTTP status used for each code. */
export const ERROR_STATUS: Record<ErrorCode, number> = {
  bad_request: 400,
  validation_failed: 400,
  payload_too_large: 413,
  unauthorized: 401,
  token_expired: 401,
  invalid_signature: 401,
  challenge_invalid: 401,
  forbidden: 403,
  device_revoked: 403,
  not_found: 404,
  conflict: 409,
  rev_conflict: 409,
  stale_key_epoch: 409,
  account_exists: 409,
  device_exists: 409,
  registration_closed: 403,
  invalid_setup_code: 403,
  invalid_invite_code: 403,
  owner_transfer_required: 409,
  account_moved: 409,
  quota_exceeded: 402,
  rate_limited: 429,
  client_outdated: 426,
  files_disabled: 501,
  upload_incomplete: 409,
  pairing_expired: 410,
  pairing_closed: 410,
  server_misconfigured: 500,
  internal: 500,
};

export const ErrorBody = def(
  "ErrorBody",
  z.object({
    code: ErrorCode,
    message: z.string(),
    /** Free-form, code-specific details (for example validation issues). */
    details: z.unknown().optional(),
  }),
);
export type ErrorBody = z.infer<typeof ErrorBody>;

/** Every non-2xx JSON response has this shape (409 mutation conflicts use `MutationBatchResponse`). */
export const ErrorResponse = def("ErrorResponse", z.object({ error: ErrorBody }));
export type ErrorResponse = z.infer<typeof ErrorResponse>;
