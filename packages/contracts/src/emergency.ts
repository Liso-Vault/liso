import { z } from "zod";
import { AccountId, b64urlOf, Epoch, TimestampMs, Uuid, VaultId } from "./common.ts";
import { def } from "./registry.ts";
import { SealedKeys, VaultKind } from "./vaults.ts";

/**
 * Emergency access (view only, Bitwarden-style). A grantor names a trusted contact (another
 * account on the same server); after the contact asks for access and the wait period passes
 * without the grantor rejecting it (or the grantor approves early), the server releases the
 * vault keys the grantor's client sealed to the contact, and the contact can read and export
 * the grantor's owned vaults. Nothing is ever writable through a grant.
 *
 * `invited` (grantor added the contact) -> `accepted` (contact agreed) -> `confirmed` (grantor
 * verified the contact's Safety Number and uploaded sealed keys) -> `recovery_requested`
 * (contact asked) -> `recovery_approved` (grantor approved, or `wait_days` passed; evaluated
 * lazily on every read). Rejecting returns a requested or approved grant to `confirmed`.
 * Revoking (grantor) or leaving (contact) deletes the grant and its keys.
 */
export const EmergencyStatus = def(
  "EmergencyStatus",
  z.enum(["invited", "accepted", "confirmed", "recovery_requested", "recovery_approved"]),
);
export type EmergencyStatus = z.infer<typeof EmergencyStatus>;

/** Only `view` exists: read and export, never takeover or password reset. */
export const EmergencyAccessType = def("EmergencyAccessType", z.enum(["view"]));
export type EmergencyAccessType = z.infer<typeof EmergencyAccessType>;

/** Limits for emergency access (owner decisions). */
export const EMERGENCY_LIMITS = {
  /** Trusted contacts per grantor. */
  maxContacts: 5,
  minWaitDays: 1,
  maxWaitDays: 30,
  defaultWaitDays: 7,
  /** Sealed key entries one request may upload. */
  maxKeysPerRequest: 500,
  /** Sealed key entries one grant may hold (vaults x epochs). */
  maxKeysPerGrant: 5000,
} as const;

export const EmergencyWaitDays = z
  .number()
  .int()
  .min(EMERGENCY_LIMITS.minWaitDays)
  .max(EMERGENCY_LIMITS.maxWaitDays);

/**
 * One vault key for one epoch, sealed to the contact and signed by the grantor: exactly the
 * crypto-spec §15.5 shared vault key entry v3 (4593 bytes decoded / 6124 base64url chars),
 * with the grantor as signer and the contact as recipient (spec §15.9).
 */
export const EmergencyKeyEntry = def(
  "EmergencyKeyEntry",
  z.object({
    vault_id: VaultId,
    epoch: Epoch,
    entry: b64urlOf(4593),
  }),
);
export type EmergencyKeyEntry = z.infer<typeof EmergencyKeyEntry>;

/** Which (vault, epoch) keys a grant holds; the grantor's client fills in what is missing. */
export const EmergencyKeyRef = def(
  "EmergencyKeyRef",
  z.object({ vault_id: VaultId, epoch: Epoch }),
);
export type EmergencyKeyRef = z.infer<typeof EmergencyKeyRef>;

export const EmergencyGrant = def(
  "EmergencyGrant",
  z.object({
    grant_id: Uuid,
    grantor_account_id: AccountId,
    grantee_account_id: AccountId,
    status: EmergencyStatus,
    access_type: EmergencyAccessType,
    wait_days: EmergencyWaitDays,
    created_at: TimestampMs,
    updated_at: TimestampMs,
    /** When the contact asked for access (null when no request is open). */
    requested_at: TimestampMs.nullable(),
    /** When access opens on its own (`requested_at + wait_days`), null without a request. */
    release_at: TimestampMs.nullable(),
    /** When access was granted (early approval or the end of the wait). */
    approved_at: TimestampMs.nullable(),
    /** Grantor's view only: the (vault, epoch) keys stored for this grant. */
    keys: z.array(EmergencyKeyRef).optional(),
  }),
);
export type EmergencyGrant = z.infer<typeof EmergencyGrant>;

export const EmergencyGrantListResponse = def(
  "EmergencyGrantListResponse",
  z.object({ grants: z.array(EmergencyGrant) }),
);
export type EmergencyGrantListResponse = z.infer<typeof EmergencyGrantListResponse>;

export const EmergencyGrantResponse = def(
  "EmergencyGrantResponse",
  z.object({ grant: EmergencyGrant }),
);
export type EmergencyGrantResponse = z.infer<typeof EmergencyGrantResponse>;

/** `POST /v1/emergency/contacts`: name a trusted contact. */
export const EmergencyInviteRequest = def(
  "EmergencyInviteRequest",
  z.object({ grantee_account_id: AccountId, wait_days: EmergencyWaitDays }),
);
export type EmergencyInviteRequest = z.infer<typeof EmergencyInviteRequest>;

/** `POST .../confirm` and `POST .../keys`: sealed key entries for vaults the grantor owns. */
export const EmergencyKeysRequest = def(
  "EmergencyKeysRequest",
  z.object({ keys: z.array(EmergencyKeyEntry).max(EMERGENCY_LIMITS.maxKeysPerRequest) }),
);
export type EmergencyKeysRequest = z.infer<typeof EmergencyKeysRequest>;

/** `POST /v1/emergency/contacts/:grant_id/wait`. */
export const EmergencyWaitRequest = def(
  "EmergencyWaitRequest",
  z.object({ wait_days: EmergencyWaitDays }),
);
export type EmergencyWaitRequest = z.infer<typeof EmergencyWaitRequest>;

/** One of the grantor's owned vaults with the keys released to the contact (epoch -> entry). */
export const EmergencyVault = def(
  "EmergencyVault",
  z.object({ vault_id: VaultId, kind: VaultKind, sealed_vault_keys: SealedKeys }),
);
export type EmergencyVault = z.infer<typeof EmergencyVault>;

/** `GET /v1/emergency/granted/:grant_id/vaults`: only once the grant is `recovery_approved`. */
export const EmergencyVaultListResponse = def(
  "EmergencyVaultListResponse",
  z.object({
    grant_id: Uuid,
    grantor_account_id: AccountId,
    vaults: z.array(EmergencyVault),
  }),
);
export type EmergencyVaultListResponse = z.infer<typeof EmergencyVaultListResponse>;
