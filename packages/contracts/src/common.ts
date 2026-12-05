import { z } from "zod";
import { def } from "./registry.ts";

/** Wire protocol version (the `/v1` prefix). */
export const PROTOCOL_VERSION = 1;

/** Limits shared by server and clients. */
export const LIMITS = {
  /** Max decoded record ciphertext (PLAN §5.4). */
  maxRecordCiphertextBytes: 256 * 1024,
  /**
   * Max canonical plaintext of one record (crypto-spec §6: the 256 KiB RecordBlob minus the
   * version byte, 24-byte nonce and 16-byte tag). See `records.ts`.
   */
  maxRecordPlaintextBytes: 256 * 1024 - 41,
  /** Max mutations per `POST /v1/vaults/:id/mutations` batch. */
  maxMutationsPerBatch: 100,
  /** Max JSON request body for ordinary endpoints. */
  maxJsonBodyBytes: 1024 * 1024,
  /** Max JSON request body for a mutation batch. */
  maxMutationBodyBytes: 8 * 1024 * 1024,
  /** File multipart part size: every part is exactly this size except the last (PLAN §6.6). */
  filePartBytes: 8 * 1024 * 1024,
  /** R2 multipart max parts. */
  maxFileParts: 10_000,
  /** Default and max page size for `GET /changes`. */
  changesPageSize: 500,
  /** Records inlined in a `vault_changed` socket event are capped at this many serialized bytes. */
  inlineEventBytes: 16 * 1024,
  /** Access token lifetime. */
  accessTokenSeconds: 300,
  /** Auth challenge lifetime. */
  challengeSeconds: 120,
  /** Pairing session lifetime. */
  pairingSeconds: 120,
  /** Pairing code attempts before the channel closes. */
  pairingMaxAttempts: 3,
  /** Allowed clock skew for signed statements carrying `created_at`. */
  statementSkewSeconds: 600,
  /** Revisions kept per record, and their max age. */
  revisionsPerRecord: 20,
  revisionMaxAgeDays: 90,
  /** Agent approval request lifetime (crypto-spec §15.11). */
  approvalSeconds: 120,
  /** Max agent approval request ciphertext. */
  maxApprovalCiphertextBytes: 8192,
  /** Max `grant_seconds` and `pause_seconds` in a signed approval answer. */
  maxApprovalGrantSeconds: 28800,
  /** "Trust this agent" (crypto-spec §15.11/§15.12). */
  maxAgentTrustSeconds: 86400,
  maxApprovalPauseSeconds: 86400,
  /** Skew the CLI allows between an answer's `decided_at` and the request's `expires_at`. */
  approvalSkewSeconds: 30,
  /** Pending approval requests per account, and new requests per account per minute. */
  maxPendingApprovals: 5,
  approvalsPerMinute: 30,
  /** Default and max long-poll of `GET /v1/approvals/:id/wait`. */
  approvalWaitSeconds: 25,
  /** At most one push per device per this many seconds (coalesced). */
  pushIntervalSeconds: 10,
} as const;

/** base64url without padding (RFC 4648 §5). Every binary field on the wire uses it. */
export const B64Url = z.string().regex(/^[A-Za-z0-9_-]*$/, "base64url without padding");

/** base64url of exactly `bytes` bytes. */
export function b64urlOf(bytes: number) {
  const len = Math.ceil((bytes * 4) / 3);
  return B64Url.length(len);
}

export const Ed25519PublicKey = b64urlOf(32);
export const Ed25519Signature = b64urlOf(64);
export const Sha256Hash = b64urlOf(32);
export const XWingPublicKey = b64urlOf(1216);
export const MlDsa65PublicKey = b64urlOf(1952);
export const MlDsa65Signature = b64urlOf(3309);

export const KemAlgorithm = def("KemAlgorithm", z.enum(["xwing"]));
export type KemAlgorithm = z.infer<typeof KemAlgorithm>;

/** Lowercase canonical UUID (any version; account ids are UUIDv7). */
export const Uuid = z
  .string()
  .regex(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/, "lowercase uuid");

export const AccountId = Uuid;
export const DeviceId = Uuid;
export const VaultId = Uuid;
export const FileId = Uuid;
export const MutationId = Uuid;
export const RecordId = z.string().regex(/^[A-Za-z0-9_-]{1,64}$/, "1-64 chars of [A-Za-z0-9_-]");
export const RecordType = z.string().regex(/^[a-z0-9_.-]{1,48}$/, "1-48 chars of [a-z0-9_.-]");

/** Milliseconds since the Unix epoch. */
export const TimestampMs = z.number().int().nonnegative();

/** Non-negative integer counters (rev, seq, epoch, versions). */
export const Counter = z.number().int().nonnegative();
export const Epoch = z.number().int().positive();

export const SemVer = z.string().regex(/^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$/, "semver");

export const DevicePlatform = def(
  "DevicePlatform",
  z.enum(["ios", "android", "macos", "windows", "linux", "web", "extension", "cli"]),
);
export type DevicePlatform = z.infer<typeof DevicePlatform>;

export const VaultRole = def("VaultRole", z.enum(["owner", "admin", "editor", "viewer"]));
export type VaultRole = z.infer<typeof VaultRole>;

export const RegistrationMode = def("RegistrationMode", z.enum(["owner", "invite", "open"]));
export type RegistrationMode = z.infer<typeof RegistrationMode>;

/** `{ok: true}` acknowledgement for endpoints with nothing else to return. */
export const OkResponse = def("OkResponse", z.object({ ok: z.literal(true) }));
export type OkResponse = z.infer<typeof OkResponse>;
