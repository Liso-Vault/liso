import { z } from "zod";
import {
  AccountId,
  B64Url,
  b64urlOf,
  Counter,
  DeviceId,
  Ed25519PublicKey,
  Ed25519Signature,
  MlDsa65PublicKey,
  MlDsa65Signature,
  TimestampMs,
  VaultId,
  XWingPublicKey,
} from "./common.ts";
import { DeviceEnrollRequest, DeviceInfo } from "./devices.ts";
import { def } from "./registry.ts";

/** Short shareable id: base32 (RFC 4648, no padding) of the identity key hash, computed by clients. */
export const LisoId = z.string().regex(/^[A-Z2-7]{8,64}$/, "base32 uppercase, 8-64 chars");

// ---------------------------------------------------------------------------------------------
// Auth
// ---------------------------------------------------------------------------------------------

/** `POST /v1/auth/challenge` body. */
export const AuthChallengeRequest = def("AuthChallengeRequest", z.object({}));
export type AuthChallengeRequest = z.infer<typeof AuthChallengeRequest>;

/** A single-use, server-MACed challenge valid for `LIMITS.challengeSeconds`. */
export const AuthChallengeResponse = def(
  "AuthChallengeResponse",
  z.object({ challenge: B64Url.min(16).max(512), expires_at: TimestampMs }),
);
export type AuthChallengeResponse = z.infer<typeof AuthChallengeResponse>;

/** Signed by the device key with purpose `auth`. */
export const AuthStatement = def(
  "AuthStatement",
  z.object({ challenge: B64Url, account_id: AccountId, device_id: DeviceId }),
);
export type AuthStatement = z.infer<typeof AuthStatement>;

/** `POST /v1/auth/session`: exchange a device-signed challenge for a 5-minute access token. */
export const SessionRequest = def(
  "SessionRequest",
  z.object({
    account_id: AccountId,
    device_id: DeviceId,
    challenge: B64Url,
    signature: Ed25519Signature,
    pq_signature: MlDsa65Signature,
  }),
);
export type SessionRequest = z.infer<typeof SessionRequest>;

export const SessionResponse = def(
  "SessionResponse",
  z.object({
    access_token: z.string().min(16),
    token_type: z.literal("Bearer"),
    expires_at: TimestampMs,
    account_id: AccountId,
    device_id: DeviceId,
  }),
);
export type SessionResponse = z.infer<typeof SessionResponse>;

/** Signed by the Recovery Auth Key with purpose `recovery_auth`. */
export const RecoveryAuthStatement = def(
  "RecoveryAuthStatement",
  z.object({ challenge: B64Url, recovery_auth_pubkey: Ed25519PublicKey }),
);
export type RecoveryAuthStatement = z.infer<typeof RecoveryAuthStatement>;

/** `POST /v1/auth/recovery`: recovery-phrase login on a new device; returns the account bundle. */
export const RecoveryLoginRequest = def(
  "RecoveryLoginRequest",
  z.object({
    recovery_auth_pubkey: Ed25519PublicKey,
    pq_recovery_auth_pubkey: MlDsa65PublicKey,
    challenge: B64Url,
    signature: Ed25519Signature,
    pq_signature: MlDsa65Signature,
  }),
);
export type RecoveryLoginRequest = z.infer<typeof RecoveryLoginRequest>;

// ---------------------------------------------------------------------------------------------
// Account bundle
// ---------------------------------------------------------------------------------------------

export const KdfParams = def(
  "KdfParams",
  z.object({
    alg: z.literal("argon2id"),
    m_kib: z
      .number()
      .int()
      .min(8 * 1024)
      .max(4 * 1024 * 1024),
    t: z.number().int().min(1).max(64),
    p: z.number().int().min(1).max(16),
    salt: b64urlOf(16),
  }),
);
export type KdfParams = z.infer<typeof KdfParams>;

/** An XChaCha20-Poly1305 wrapped key, tagged `{v, alg, kid}` (PLAN §5.1). */
export const WrappedKey = def(
  "WrappedKey",
  z.object({
    v: z.number().int().positive(),
    alg: z.string().min(1).max(64),
    kid: z.string().min(1).max(128),
    nonce: b64urlOf(24),
    ct: B64Url.min(1).max(64 * 1024),
  }),
);
export type WrappedKey = z.infer<typeof WrappedKey>;

export const SlotType = def("SlotType", z.enum(["recovery", "password"]));
export type SlotType = z.infer<typeof SlotType>;

/** A slot wrapping the Account Master Key under a Recovery KEK or Password KEK. */
export const AccountSlot = def(
  "AccountSlot",
  z.object({
    type: SlotType,
    wrapped_amk: WrappedKey,
    /** Present for password slots. */
    kdf: KdfParams.optional(),
  }),
);
export type AccountSlot = z.infer<typeof AccountSlot>;

/** Opaque to the server: slots plus the AMK-wrapped Account Keyset. Device-local biometric slots never leave the device. */
export const AccountBundle = def(
  "AccountBundle",
  z.object({
    format: z.literal(1),
    slots: z.array(AccountSlot).min(1).max(8),
    wrapped_keyset: WrappedKey,
  }),
);
export type AccountBundle = z.infer<typeof AccountBundle>;

export const AccountInfo = def(
  "AccountInfo",
  z.object({
    account_id: AccountId,
    liso_id: LisoId,
    identity_pubkey: Ed25519PublicKey,
    recovery_auth_pubkey: Ed25519PublicKey,
    pq_sharing_pubkey: XWingPublicKey,
    pq_identity_pubkey: MlDsa65PublicKey,
    pq_recovery_auth_pubkey: MlDsa65PublicKey,
    key_binding_sig: Ed25519Signature,
    pq_key_binding_sig: MlDsa65Signature,
    bundle: AccountBundle,
    /** Incremented by the server on every bundle change; used for optimistic concurrency. */
    bundle_version: Counter,
    is_admin: z.boolean(),
    created_at: TimestampMs,
  }),
);
export type AccountInfo = z.infer<typeof AccountInfo>;

export const RecoveryLoginResponse = def(
  "RecoveryLoginResponse",
  z.object({ account: AccountInfo }),
);
export type RecoveryLoginResponse = z.infer<typeof RecoveryLoginResponse>;

// ---------------------------------------------------------------------------------------------
// Registration
// ---------------------------------------------------------------------------------------------

/** Signed by the Recovery Auth Key with purpose `register`. */
export const RegisterStatement = def(
  "RegisterStatement",
  z.object({
    challenge: B64Url,
    account_id: AccountId,
    liso_id: LisoId,
    identity_pubkey: Ed25519PublicKey,
    recovery_auth_pubkey: Ed25519PublicKey,
    pq_sharing_pubkey: XWingPublicKey,
    pq_identity_pubkey: MlDsa65PublicKey,
    pq_recovery_auth_pubkey: MlDsa65PublicKey,
    key_binding_sig: Ed25519Signature,
    pq_key_binding_sig: MlDsa65Signature,
  }),
);
export type RegisterStatement = z.infer<typeof RegisterStatement>;

/**
 * `POST /v1/accounts`. `setup_code` is required for the first account on `owner`/`invite`
 * servers (it becomes the admin); `invite_code` afterwards.
 */
export const RegisterRequest = def(
  "RegisterRequest",
  z.object({
    account_id: AccountId,
    liso_id: LisoId,
    identity_pubkey: Ed25519PublicKey,
    recovery_auth_pubkey: Ed25519PublicKey,
    pq_sharing_pubkey: XWingPublicKey,
    pq_identity_pubkey: MlDsa65PublicKey,
    pq_recovery_auth_pubkey: MlDsa65PublicKey,
    key_binding_sig: Ed25519Signature,
    pq_key_binding_sig: MlDsa65Signature,
    bundle: AccountBundle,
    challenge: B64Url,
    recovery_signature: Ed25519Signature,
    pq_recovery_signature: MlDsa65Signature,
    device: DeviceEnrollRequest,
    setup_code: z.string().min(6).max(128).optional(),
    invite_code: z.string().min(6).max(128).optional(),
  }),
);
export type RegisterRequest = z.infer<typeof RegisterRequest>;

export const RegisterResponse = def(
  "RegisterResponse",
  z.object({ account: AccountInfo, device: DeviceInfo, session: SessionResponse }),
);
export type RegisterResponse = z.infer<typeof RegisterResponse>;

/** Admin (or any account in `invite` mode) mints a one-time registration invite code. */
export const RegistrationInviteCreateRequest = def(
  "RegistrationInviteCreateRequest",
  z.object({
    expires_in_seconds: z
      .number()
      .int()
      .min(60)
      .max(30 * 86400)
      .optional(),
  }),
);
export type RegistrationInviteCreateRequest = z.infer<typeof RegistrationInviteCreateRequest>;

export const RegistrationInviteResponse = def(
  "RegistrationInviteResponse",
  z.object({ code: z.string(), expires_at: TimestampMs }),
);
export type RegistrationInviteResponse = z.infer<typeof RegistrationInviteResponse>;

// ---------------------------------------------------------------------------------------------
// Account management
// ---------------------------------------------------------------------------------------------

/** Signed by the NEW Recovery Auth Key with purpose `recovery_rotate`. */
export const RecoveryRotateStatement = def(
  "RecoveryRotateStatement",
  z.object({
    challenge: B64Url,
    account_id: AccountId,
    new_recovery_auth_pubkey: Ed25519PublicKey,
    new_pq_recovery_auth_pubkey: MlDsa65PublicKey,
  }),
);
export type RecoveryRotateStatement = z.infer<typeof RecoveryRotateStatement>;

export const RecoveryRotation = def(
  "RecoveryRotation",
  z.object({
    new_recovery_auth_pubkey: Ed25519PublicKey,
    new_pq_recovery_auth_pubkey: MlDsa65PublicKey,
    challenge: B64Url,
    signature: Ed25519Signature,
    pq_signature: MlDsa65Signature,
  }),
);
export type RecoveryRotation = z.infer<typeof RecoveryRotation>;

/** Signed by identity keys binding PQ public keys to the account (SPEC §8.4). */
export const KeyBindingStatement = def(
  "KeyBindingStatement",
  z.object({
    v: z.literal(2),
    account_id: AccountId,
    identity_pubkey: Ed25519PublicKey,
    pq_sharing_pubkey: XWingPublicKey,
    pq_identity_pubkey: MlDsa65PublicKey,
  }),
);
export type KeyBindingStatement = z.infer<typeof KeyBindingStatement>;

/** `PUT /v1/account/bundle`: password change, slot change or recovery phrase rotation. */
export const BundleUpdateRequest = def(
  "BundleUpdateRequest",
  z.object({
    expected_version: Counter,
    bundle: AccountBundle,
    recovery_rotation: RecoveryRotation.optional(),
  }),
);
export type BundleUpdateRequest = z.infer<typeof BundleUpdateRequest>;

/** Signed by the identity key with purpose `account_delete`. */
export const AccountDeleteStatement = def(
  "AccountDeleteStatement",
  z.object({ challenge: B64Url, account_id: AccountId }),
);
export type AccountDeleteStatement = z.infer<typeof AccountDeleteStatement>;

/** `DELETE /v1/account`. Fails with `owner_transfer_required` while the account owns shared vaults with other members, unless `delete_owned_shared_vaults`. */
export const AccountDeleteRequest = def(
  "AccountDeleteRequest",
  z.object({
    challenge: B64Url,
    signature: Ed25519Signature,
    pq_signature: MlDsa65Signature,
    delete_owned_shared_vaults: z.boolean().optional(),
  }),
);
export type AccountDeleteRequest = z.infer<typeof AccountDeleteRequest>;

/**
 * Signed by the identity keys with purpose `account_moved`: the account now lives on
 * `to_server`. The old server keeps the notice, refuses further writes and keeps the notice
 * after the account is deleted, so the account's other devices can follow (crypto-spec §15.10).
 */
export const AccountMovedStatement = def(
  "AccountMovedStatement",
  z.object({
    challenge: B64Url,
    account_id: AccountId,
    to_server: z.string().url().max(2048),
    moved_at: TimestampMs,
  }),
);
export type AccountMovedStatement = z.infer<typeof AccountMovedStatement>;

/** `POST /v1/account/moved`. */
export const AccountMovedRequest = def(
  "AccountMovedRequest",
  z.object({
    challenge: B64Url,
    to_server: z.string().url().max(2048),
    moved_at: TimestampMs,
    signature: Ed25519Signature,
    pq_signature: MlDsa65Signature,
  }),
);
export type AccountMovedRequest = z.infer<typeof AccountMovedRequest>;

/** The stored notice: the statement plus both identity signatures (verify with purpose `account_moved`). */
export const AccountMovedNotice = def(
  "AccountMovedNotice",
  z.object({
    challenge: B64Url,
    account_id: AccountId,
    to_server: z.string().url().max(2048),
    moved_at: TimestampMs,
    signature: Ed25519Signature,
    pq_signature: MlDsa65Signature,
  }),
);
export type AccountMovedNotice = z.infer<typeof AccountMovedNotice>;

/** `GET`/`POST /v1/account/moved`; also the `details.notice` of `account_moved` errors. */
export const AccountMovedResponse = def(
  "AccountMovedResponse",
  z.object({ moved: AccountMovedNotice.nullable() }),
);
export type AccountMovedResponse = z.infer<typeof AccountMovedResponse>;

export const AccountDeleteResponse = def(
  "AccountDeleteResponse",
  z.object({
    deleted: z.literal(true),
    vaults_deleted: z.array(VaultId),
    vaults_left: z.array(VaultId),
  }),
);
export type AccountDeleteResponse = z.infer<typeof AccountDeleteResponse>;

/** `GET /v1/accounts/lookup?liso_id=` or `?account_id=`: public keys for sharing. */
export const AccountLookupResponse = def(
  "AccountLookupResponse",
  z.object({
    account_id: AccountId,
    liso_id: LisoId,
    identity_pubkey: Ed25519PublicKey,
    pq_sharing_pubkey: XWingPublicKey,
    pq_identity_pubkey: MlDsa65PublicKey,
    key_binding_sig: Ed25519Signature,
    pq_key_binding_sig: MlDsa65Signature,
  }),
);
export type AccountLookupResponse = z.infer<typeof AccountLookupResponse>;

/** `POST /v1/devices/enroll` response: the device plus a first access token. */
export const DeviceEnrollResponse = def(
  "DeviceEnrollResponse",
  z.object({ device: DeviceInfo, session: SessionResponse }),
);
export type DeviceEnrollResponse = z.infer<typeof DeviceEnrollResponse>;
