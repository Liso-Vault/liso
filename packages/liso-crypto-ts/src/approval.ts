// Agent approvals (SPEC §15.11): the encrypted request relayed by the sync server and the
// hybrid-signed answer statement (purpose `agent_approval`).
import { aeadDecrypt, aeadEncrypt, newNonce } from "./aead.js";
import {
  bytesEqual,
  encodeTuple,
  fromBase64Url,
  fromUtf8,
  requireLength,
  u64,
  utf8,
  uuidFromBytes,
} from "./encoding.js";
import { fail, LisoCryptoError } from "./errors.js";
import { hkdfSha256, hmacSha256, sha256 } from "./hash.js";
import { type HybridSignature, hybridSign, hybridVerify } from "./pq-sign.js";

export const AGENT_APPROVAL_LABEL = "liso/v2/agent-approval";
/** Max request ciphertext (plaintext + 16-byte tag). */
export const AGENT_APPROVAL_MAX_CIPHERTEXT_BYTES = 8192;
export const AGENT_APPROVAL_MAX_GRANT_SECONDS = 28800;
export const AGENT_APPROVAL_MAX_PAUSE_SECONDS = 86400;
/** Longest "Trust this agent" grant (`trust_seconds`). */
export const AGENT_APPROVAL_MAX_TRUST_SECONDS = 86400;
/** HKDF label of the key that authenticates stored agent trust (SPEC §15.12). */
export const AGENT_TRUST_LABEL = "liso/v2/agent-trust";
/** Clock skew the CLI allows between `decided_at` and `expires_at`. */
export const AGENT_APPROVAL_SKEW_MS = 30000;
export const AGENT_APPROVAL_SIGNATURE_PURPOSE = "agent_approval";

export interface AgentApprovalContext {
  /** 16 raw bytes. */
  accountId: Uint8Array;
  /** 16 raw bytes. */
  approvalId: Uint8Array;
  /** 16 raw bytes. */
  requesterDeviceId: Uint8Array;
  /** Unix time in milliseconds. */
  expiresAtMs: number | bigint;
}

export interface SealedAgentApprovalRequest {
  ciphertext: Uint8Array;
  nonce: Uint8Array;
  /** SHA-256 of the exact plaintext bytes. */
  requestHash: Uint8Array;
}

export interface OpenedAgentApprovalRequest {
  plaintext: Uint8Array;
  /** The parsed plaintext object (contracts `ApprovalRequestPlaintext`). */
  request: Record<string, unknown>;
  requestHash: Uint8Array;
}

export type AgentApprovalAnswerDecision = "approve" | "deny";

/** Contracts `ApprovalAnswerStatement` (wire JSON field names). */
export interface AgentApprovalAnswerStatement {
  v: 1;
  account_id: string;
  approval_id: string;
  /** base64url of the 32-byte request hash. */
  request_hash: string;
  requester_device_id: string;
  approver_device_id: string;
  decision: AgentApprovalAnswerDecision;
  grant_seconds: number;
  pause_seconds: number;
  decided_at: number;
  /** "Trust this agent" seconds; omitted (0) in older statements. */
  trust_seconds?: number;
}

// ---------------------------------------------------------------- request

/** aad = T("liso/v2/agent-approval", account_id, approval_id, requester_device_id, u64 expires_at_ms). */
export function agentApprovalAad(ctx: AgentApprovalContext): Uint8Array {
  requireLength(ctx.accountId, 16, "accountId");
  requireLength(ctx.approvalId, 16, "approvalId");
  requireLength(ctx.requesterDeviceId, 16, "requesterDeviceId");
  return encodeTuple([
    AGENT_APPROVAL_LABEL,
    ctx.accountId,
    ctx.approvalId,
    ctx.requesterDeviceId,
    u64(ctx.expiresAtMs),
  ]);
}

/** request_hash = SHA-256(plaintext bytes). */
export function agentApprovalRequestHash(plaintext: Uint8Array): Uint8Array {
  return sha256(plaintext);
}

/** Canonical JSON bytes of a request plaintext object (`v` must be 1; omit absent fields). */
export function encodeAgentApprovalRequest(request: Record<string, unknown>): Uint8Array {
  if (request.v !== 1) fail("invalid_argument", "request v must be 1");
  return utf8(canonical(request));
}

function checkPlaintext(
  plaintext: Uint8Array,
  ctx: AgentApprovalContext,
  code: "malformed" | "invalid_argument",
): Record<string, unknown> {
  let parsed: unknown;
  try {
    parsed = JSON.parse(fromUtf8(plaintext));
  } catch (e) {
    if (e instanceof LisoCryptoError) fail(code, "request is not UTF-8");
    return fail(code, "request is not JSON");
  }
  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
    fail(code, "request is not a JSON object");
  }
  const obj = parsed as Record<string, unknown>;
  if (obj.v !== 1) fail(code === "malformed" ? "unsupported" : code, "request version");
  if (typeof obj.expires_at !== "number" || obj.expires_at !== Number(ctx.expiresAtMs)) {
    fail(code, "expires_at does not match the AAD");
  }
  const requester = obj.requester as Record<string, unknown> | null | undefined;
  if (
    requester === null ||
    typeof requester !== "object" ||
    requester.device_id !== uuidFromBytes(ctx.requesterDeviceId)
  ) {
    fail(code, "requester.device_id does not match the AAD");
  }
  return obj;
}

/** Seals a request plaintext (SPEC §15.11). Production code never passes `nonce`. */
export function sealAgentApprovalRequest(
  input: AgentApprovalContext & {
    approvalKey: Uint8Array;
    plaintext: Uint8Array;
    nonce?: Uint8Array;
  },
): SealedAgentApprovalRequest {
  requireLength(input.approvalKey, 32, "approvalKey");
  const aad = agentApprovalAad(input);
  if (input.plaintext.length + 16 > AGENT_APPROVAL_MAX_CIPHERTEXT_BYTES) {
    fail("too_large", "approval request too large");
  }
  checkPlaintext(input.plaintext, input, "invalid_argument");
  const nonce = input.nonce ?? newNonce();
  const ciphertext = aeadEncrypt(input.approvalKey, nonce, input.plaintext, aad);
  return { ciphertext, nonce, requestHash: agentApprovalRequestHash(input.plaintext) };
}

/** Opens a request, checking in the SPEC §15.11 order. */
export function openAgentApprovalRequest(
  input: AgentApprovalContext & {
    approvalKey: Uint8Array;
    nonce: Uint8Array;
    ciphertext: Uint8Array;
  },
): OpenedAgentApprovalRequest {
  requireLength(input.approvalKey, 32, "approvalKey");
  const aad = agentApprovalAad(input);
  if (input.ciphertext.length > AGENT_APPROVAL_MAX_CIPHERTEXT_BYTES) {
    fail("too_large", "approval request too large");
  }
  if (input.nonce.length !== 24) fail("malformed", "nonce must be 24 bytes");
  const plaintext = aeadDecrypt(input.approvalKey, input.nonce, input.ciphertext, aad);
  const request = checkPlaintext(plaintext, input, "malformed");
  return { plaintext, request, requestHash: agentApprovalRequestHash(plaintext) };
}

// ---------------------------------------------------------------- answer

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

const intIn = (v: unknown, max: number): v is number =>
  typeof v === "number" && Number.isSafeInteger(v) && v >= 0 && v <= max;

/** Returns the reason a statement breaks a SPEC §15.11 rule, or null when it is valid. */
export function agentApprovalStatementError(s: AgentApprovalAnswerStatement): string | null {
  if (s === null || typeof s !== "object") return "statement";
  if (s.v !== 1) return "v";
  for (const k of ["account_id", "approval_id", "requester_device_id", "approver_device_id"]) {
    const v = (s as unknown as Record<string, unknown>)[k];
    if (typeof v !== "string" || !UUID_RE.test(v)) return k;
  }
  if (typeof s.request_hash !== "string") return "request_hash";
  try {
    if (fromBase64Url(s.request_hash).length !== 32) return "request_hash";
  } catch {
    return "request_hash";
  }
  if (s.decision !== "approve" && s.decision !== "deny") return "decision";
  if (!intIn(s.grant_seconds, AGENT_APPROVAL_MAX_GRANT_SECONDS)) return "grant_seconds";
  if (!intIn(s.pause_seconds, AGENT_APPROVAL_MAX_PAUSE_SECONDS)) return "pause_seconds";
  if (s.decision === "deny" && s.grant_seconds !== 0) return "grant_seconds";
  if (s.decision === "approve" && s.pause_seconds !== 0) return "pause_seconds";
  const trust = s.trust_seconds ?? 0;
  if (!intIn(trust, AGENT_APPROVAL_MAX_TRUST_SECONDS)) return "trust_seconds";
  if (trust !== 0 && (s.decision !== "approve" || s.grant_seconds !== 0)) return "trust_seconds";
  if (!intIn(s.decided_at, Number.MAX_SAFE_INTEGER)) return "decided_at";
  return null;
}

/**
 * signingBytes("agent_approval", statement) over exactly the ten statement fields plus
 * `trust_seconds` when it is not 0 (extra keys are ignored). Throws `invalid_argument` for a statement that breaks a rule.
 */
export function agentApprovalAnswerSigningBytes(s: AgentApprovalAnswerStatement): Uint8Array {
  const err = agentApprovalStatementError(s);
  if (err !== null) fail("invalid_argument", `approval statement: ${err}`);
  const picked = {
    v: s.v,
    account_id: s.account_id,
    approval_id: s.approval_id,
    request_hash: s.request_hash,
    requester_device_id: s.requester_device_id,
    approver_device_id: s.approver_device_id,
    decision: s.decision,
    grant_seconds: s.grant_seconds,
    pause_seconds: s.pause_seconds,
    decided_at: s.decided_at,
    ...((s.trust_seconds ?? 0) !== 0 ? { trust_seconds: s.trust_seconds } : {}),
  };
  return utf8(`liso/v2/sig/${AGENT_APPROVAL_SIGNATURE_PURPOSE}\n${canonical(picked)}`);
}

/** Hybrid device signature (Ed25519 + ML-DSA-65, hedged) over the answer statement. */
export function signAgentApprovalAnswer(
  s: AgentApprovalAnswerStatement,
  deviceSecretKey: Uint8Array,
  pqDeviceSecretKey: Uint8Array,
  opts: { deterministic?: boolean } = {},
): HybridSignature {
  return hybridSign(agentApprovalAnswerSigningBytes(s), deviceSecretKey, pqDeviceSecretKey, opts);
}

/** True only when the statement is valid and BOTH signatures verify. Never throws. */
export function verifyAgentApprovalAnswer(
  s: AgentApprovalAnswerStatement,
  signature: HybridSignature,
  devicePublicKey: Uint8Array,
  pqDevicePublicKey: Uint8Array,
): boolean {
  if (agentApprovalStatementError(s) !== null) return false;
  return hybridVerify(
    signature,
    agentApprovalAnswerSigningBytes(s),
    devicePublicKey,
    pqDevicePublicKey,
  );
}

/** Constant-time compare of a statement's `request_hash` with the hash of the sealed request. */
export function agentApprovalRequestHashMatches(
  s: AgentApprovalAnswerStatement,
  requestHash: Uint8Array,
): boolean {
  try {
    return bytesEqual(fromBase64Url(s.request_hash), requestHash);
  } catch {
    return false;
  }
}

// ---------------------------------------------------------------- canonical JSON (SPEC §15.1)

function canonical(v: unknown): string {
  if (v === null) return "null";
  switch (typeof v) {
    case "string":
      return JSON.stringify(v);
    case "boolean":
      return v ? "true" : "false";
    case "number":
      if (!Number.isSafeInteger(v)) fail("invalid_argument", "canonical JSON: safe integers only");
      return String(v);
    case "object": {
      if (Array.isArray(v)) return `[${v.map(canonical).join(",")}]`;
      const o = v as Record<string, unknown>;
      const keys = Object.keys(o)
        .filter((k) => o[k] !== undefined)
        .sort();
      return `{${keys.map((k) => `${JSON.stringify(k)}:${canonical(o[k])}`).join(",")}}`;
    }
    default:
      return fail("invalid_argument", `canonical JSON: unsupported ${typeof v}`);
  }
}

// ---------------------------------------------------------------- stored trust (SPEC §15.12)

/** trust_key = HKDF(AMK, "liso/v2/agent-trust", 32). */
export function agentTrustKey(amk: Uint8Array): Uint8Array {
  requireLength(amk, 32, "amk");
  return hkdfSha256(amk, AGENT_TRUST_LABEL, 32);
}

export interface AgentTrustInput {
  /** 16 raw bytes. */
  accountId: Uint8Array;
  profile: string;
  policyHash: string;
  untilMs: number;
}

/** mac = HMAC-SHA256(trust_key, T(label, account_id, utf8(profile), utf8(policy_hash), u64(until_ms))). */
export function agentTrustMac(trustKey: Uint8Array, input: AgentTrustInput): Uint8Array {
  requireLength(trustKey, 32, "trustKey");
  requireLength(input.accountId, 16, "accountId");
  if (input.profile.length === 0 || !intIn(input.untilMs, Number.MAX_SAFE_INTEGER)) {
    fail("invalid_argument", "agent trust");
  }
  return hmacSha256(
    trustKey,
    encodeTuple([
      AGENT_TRUST_LABEL,
      input.accountId,
      utf8(input.profile),
      utf8(input.policyHash),
      u64(input.untilMs),
    ]),
  );
}

/** Constant-time check of a stored trust MAC. Never throws. */
export function verifyAgentTrustMac(
  trustKey: Uint8Array,
  mac: Uint8Array,
  input: AgentTrustInput,
): boolean {
  try {
    return bytesEqual(agentTrustMac(trustKey, input), mac);
  } catch {
    return false;
  }
}
