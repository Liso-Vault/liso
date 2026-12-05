import { z } from "zod";
import {
  B64Url,
  b64urlOf,
  DeviceId,
  Ed25519Signature,
  LIMITS,
  MlDsa65Signature,
  Sha256Hash,
  TimestampMs,
  Uuid,
  VaultId,
} from "./common.ts";
import { def } from "./registry.ts";

/**
 * Agent approvals (crypto-spec §15.11, approvals plan §6). `liso mcp` encrypts a request under
 * `HKDF(AMK, "liso/v2/agent-approval")`, posts it, and long-polls for an answer. Approver devices
 * decrypt it, show it, and post a hybrid-signed answer (purpose `agent_approval`). The server
 * only relays: it can't read the request and can't forge the answer.
 *
 * - `POST /v1/approvals` (requester) -> `ApprovalResponse`; 409 on a duplicate id, 429 over limits.
 * - `GET /v1/approvals?state=pending` (approver-capable device) -> `ApprovalListResponse`.
 * - `GET /v1/approvals/:approval_id` (any account device) -> `ApprovalResponse`.
 * - `POST /v1/approvals/:approval_id/answer` (approver) -> `ApprovalResponse`; first valid wins.
 * - `GET /v1/approvals/:approval_id/wait?timeout=25` (requester) -> `ApprovalWaitResponse`.
 * - `DELETE /v1/approvals/:approval_id` (requester) cancels -> `OkResponse`.
 * - `PUT`/`DELETE /v1/devices/:device_id/push` (that device) -> `OkResponse`.
 */

export const ApprovalId = Uuid;

/** Base64url length of the largest request ciphertext. */
const MAX_CIPHERTEXT_B64 = Math.ceil((LIMITS.maxApprovalCiphertextBytes * 4) / 3);

export const ApprovalState = def(
  "ApprovalState",
  z.enum(["pending", "answered", "cancelled", "expired"]),
);
export type ApprovalState = z.infer<typeof ApprovalState>;

export const AgentApprovalDecision = def("AgentApprovalDecision", z.enum(["approve", "deny"]));
export type AgentApprovalDecision = z.infer<typeof AgentApprovalDecision>;

/** How a request ended (socket event `approval_closed`). */
export const AgentApprovalOutcome = def(
  "AgentApprovalOutcome",
  z.enum(["approved", "denied", "cancelled", "expired"]),
);
export type AgentApprovalOutcome = z.infer<typeof AgentApprovalOutcome>;

export const AgentApprovalAction = def(
  "AgentApprovalAction",
  z.enum(["read", "write", "create", "delete", "share", "exec", "external"]),
);
export type AgentApprovalAction = z.infer<typeof AgentApprovalAction>;

// Decrypted request ----------------------------------------------------------------------------

export const AgentApprovalClient = def(
  "AgentApprovalClient",
  z.object({ name: z.string().max(256), version: z.string().max(64) }),
);
export type AgentApprovalClient = z.infer<typeof AgentApprovalClient>;

export const AgentApprovalItem = def(
  "AgentApprovalItem",
  z.object({
    id: z.string().max(64),
    title: z.string().max(1024),
    vault_id: VaultId,
    vault: z.string().max(1024),
    folder: z.string().max(1024).optional(),
  }),
);
export type AgentApprovalItem = z.infer<typeof AgentApprovalItem>;

export const AgentApprovalRequester = def(
  "AgentApprovalRequester",
  z.object({ device_id: DeviceId, hostname: z.string().max(255) }),
);
export type AgentApprovalRequester = z.infer<typeof AgentApprovalRequester>;

/**
 * The request plaintext, encrypted on the wire (crypto-spec §15.11). Canonical JSON; optional
 * fields are omitted, not null. Every text is untrusted: strip control and bidi characters and
 * show it quoted.
 */
export const ApprovalRequestPlaintext = def(
  "ApprovalRequestPlaintext",
  z.object({
    v: z.literal(1),
    action: AgentApprovalAction,
    tool: z.string().max(128),
    profile: z.string().max(128),
    client: AgentApprovalClient,
    item: AgentApprovalItem.optional(),
    field: z.string().max(256).optional(),
    reason: z.string().max(2048).optional(),
    detail: z.string().max(4096).optional(),
    requested_at: TimestampMs,
    expires_at: TimestampMs,
    nonce_b64: b64urlOf(16),
    requester: AgentApprovalRequester,
    grantable: z.boolean(),
    max_grant_seconds: z.number().int().min(0).max(LIMITS.maxApprovalGrantSeconds),
    /** Offered only when the CLI honors "Trust this agent" for this request. */
    max_trust_seconds: z.number().int().min(1).max(LIMITS.maxAgentTrustSeconds).optional(),
  }),
);
export type ApprovalRequestPlaintext = z.infer<typeof ApprovalRequestPlaintext>;

// HTTP -------------------------------------------------------------------------------------------

/** Longest stored `client_hint`, in code points, after `normalizeClientHint`. */
export const MAX_CLIENT_HINT_CHARS = 40;

/**
 * Normalizes an untrusted `ApprovalCreateRequest.client_hint` for display: strips zero-width,
 * bidi and other invisible format characters and C0/C1 controls, collapses whitespace to one
 * space, trims, and truncates to `MAX_CLIENT_HINT_CHARS` code points. Returns undefined when
 * nothing is left.
 */
export function normalizeClientHint(raw: string | undefined | null): string | undefined {
  if (typeof raw !== "string") return undefined;
  const cleaned = raw
    // Zero-width, soft hyphen, Arabic letter mark, bidi marks/embeddings/isolates, word joiner,
    // invisible operators and BOM.
    .replace(/[\u00AD\u061C\u180E\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]/g, "")
    .replace(/\s+/g, " ")
    // biome-ignore lint/suspicious/noControlCharactersInRegex: stripping controls is the point
    .replace(/[\u0000-\u001F\u007F-\u009F]/g, "")
    .replace(/ {2,}/g, " ")
    .trim();
  const out = Array.from(cleaned).slice(0, MAX_CLIENT_HINT_CHARS).join("").trim();
  return out.length > 0 ? out : undefined;
}

/** `POST /v1/approvals`. Account and requester device come from the session. */
export const ApprovalCreateRequest = def(
  "ApprovalCreateRequest",
  z.object({
    approval_id: ApprovalId,
    /** 24-byte XChaCha20-Poly1305 nonce. */
    nonce: b64urlOf(24),
    /** AEAD ciphertext (with tag), at most 8192 bytes. */
    ciphertext: B64Url.min(22).max(MAX_CIPHERTEXT_B64),
    /** At most `LIMITS.approvalSeconds` after now. Bound into the AAD. */
    expires_at: TimestampMs,
    /**
     * Plaintext display name of the MCP client (e.g. "Claude Code"), for the iOS Live Activity
     * only (crypto-spec §15.11, approvals plan A6). NOT authenticated: the server, Apple and
     * anyone with the CLI's session can set it, so it is never used for a decision. Apps show the
     * authenticated `client.name` from the decrypted request everywhere else. The server
     * normalizes it with `normalizeClientHint` before storing.
     */
    client_hint: z.string().min(1).max(64).optional(),
  }),
);
export type ApprovalCreateRequest = z.infer<typeof ApprovalCreateRequest>;

/**
 * Signed by the approver device keys (Ed25519 + ML-DSA-65) with purpose `agent_approval`.
 * `grant_seconds` is 0 for `deny`; `pause_seconds` is 0 for `approve`; `trust_seconds` only with
 * `approve` and `grant_seconds` 0 (crypto-spec §15.11).
 */
export const ApprovalAnswerStatement = def(
  "ApprovalAnswerStatement",
  z.object({
    v: z.literal(1),
    account_id: Uuid,
    approval_id: ApprovalId,
    /** base64url SHA-256 of the exact request plaintext. */
    request_hash: Sha256Hash,
    requester_device_id: DeviceId,
    approver_device_id: DeviceId,
    decision: AgentApprovalDecision,
    grant_seconds: z.number().int().min(0).max(LIMITS.maxApprovalGrantSeconds),
    pause_seconds: z.number().int().min(0).max(LIMITS.maxApprovalPauseSeconds),
    decided_at: TimestampMs,
    /** "Trust this agent": approve only, with `grant_seconds` 0; omitted when 0. */
    trust_seconds: z.number().int().min(1).max(LIMITS.maxAgentTrustSeconds).optional(),
  }),
);
export type ApprovalAnswerStatement = z.infer<typeof ApprovalAnswerStatement>;

/** `POST /v1/approvals/:approval_id/answer`; also the stored answer. */
export const ApprovalAnswerRequest = def(
  "ApprovalAnswerRequest",
  z.object({
    statement: ApprovalAnswerStatement,
    signature: Ed25519Signature,
    pq_signature: MlDsa65Signature,
  }),
);
export type ApprovalAnswerRequest = z.infer<typeof ApprovalAnswerRequest>;

export const ApprovalInfo = def(
  "ApprovalInfo",
  z.object({
    approval_id: ApprovalId,
    /** Null once the request closes (the server deletes the ciphertext). */
    ciphertext: B64Url.max(MAX_CIPHERTEXT_B64).nullable(),
    nonce: b64urlOf(24).nullable(),
    requester_device_id: DeviceId,
    expires_at: TimestampMs,
    state: ApprovalState,
    created_at: TimestampMs,
    /** Present when `state` is `answered`. */
    answer: ApprovalAnswerRequest.optional(),
  }),
);
export type ApprovalInfo = z.infer<typeof ApprovalInfo>;

export const ApprovalResponse = def("ApprovalResponse", z.object({ approval: ApprovalInfo }));
export type ApprovalResponse = z.infer<typeof ApprovalResponse>;

/**
 * `GET /v1/approvals?state=pending`: the account's pending, unexpired requests, oldest first,
 * with ciphertext (at most `LIMITS.maxPendingApprovals`, so small). Lets an approver catch up on
 * requests made while it was closed, locked or offline. Only non-revoked, non-CLI devices.
 */
export const ApprovalListResponse = def(
  "ApprovalListResponse",
  z.object({ approvals: z.array(ApprovalInfo).max(LIMITS.maxPendingApprovals) }),
);
export type ApprovalListResponse = z.infer<typeof ApprovalListResponse>;

/** `GET /v1/approvals/:approval_id/wait`: `pending` when the long-poll timed out. */
export const ApprovalWaitResponse = def(
  "ApprovalWaitResponse",
  z.object({ state: ApprovalState, answer: ApprovalAnswerRequest.optional() }),
);
export type ApprovalWaitResponse = z.infer<typeof ApprovalWaitResponse>;

// Push registration ----------------------------------------------------------------------------

/** `socket` registers a device for approvals that only listens on its live account socket. */
export const PushProvider = def(
  "PushProvider",
  z.enum(["apns", "fcm", "unifiedpush", "webpush", "socket"]),
);
export type PushProvider = z.infer<typeof PushProvider>;

export const PushEnvironment = def("PushEnvironment", z.enum(["prod", "sandbox"]));
export type PushEnvironment = z.infer<typeof PushEnvironment>;

/** Web Push subscription keys (RFC 8291). */
export const WebPushKeys = def(
  "WebPushKeys",
  z.object({ p256dh: B64Url.min(1).max(128), auth: B64Url.min(1).max(64) }),
);
export type WebPushKeys = z.infer<typeof WebPushKeys>;

/**
 * `PUT /v1/devices/:device_id/push`. `token` for APNs and FCM, `endpoint` for UnifiedPush and
 * Web Push (plus `keys` for Web Push), neither for `socket`. `env` is for APNs. Deleted on revoke.
 * `live_activity_token` (APNs only) is the iOS ActivityKit push-to-start token: Liso Cloud starts
 * an agent-approval Live Activity with it. Re-registering without it clears it.
 */
export const PushRegistrationRequest = def(
  "PushRegistrationRequest",
  z.object({
    provider: PushProvider,
    token: z.string().min(1).max(4096).optional(),
    endpoint: z.string().url().max(2048).optional(),
    keys: WebPushKeys.optional(),
    env: PushEnvironment.optional(),
    live_activity_token: z
      .string()
      .regex(/^[0-9a-fA-F]{8,200}$/)
      .optional(),
  }),
);
export type PushRegistrationRequest = z.infer<typeof PushRegistrationRequest>;
