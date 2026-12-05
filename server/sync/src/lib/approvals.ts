import {
  type ApprovalAnswerStatement,
  type CanonicalValue,
  fromB64Url,
  LIMITS,
} from "@liso/contracts";

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

const intIn = (v: unknown, max: number): v is number =>
  typeof v === "number" && Number.isSafeInteger(v) && v >= 0 && v <= max;

/**
 * The crypto-spec §15.11 answer statement rules, the same checks as
 * `agentApprovalStatementError` in `@liso/crypto-ts` (kept here so the server doesn't pull in
 * libsodium). Returns the offending field, or null when the statement is valid.
 */
export function approvalStatementError(s: ApprovalAnswerStatement): string | null {
  if (s === null || typeof s !== "object") return "statement";
  if (s.v !== 1) return "v";
  for (const k of [
    "account_id",
    "approval_id",
    "requester_device_id",
    "approver_device_id",
  ] as const) {
    const v = s[k];
    if (typeof v !== "string" || !UUID_RE.test(v)) return k;
  }
  if (typeof s.request_hash !== "string") return "request_hash";
  try {
    if (fromB64Url(s.request_hash).length !== 32) return "request_hash";
  } catch {
    return "request_hash";
  }
  if (s.decision !== "approve" && s.decision !== "deny") return "decision";
  if (!intIn(s.grant_seconds, LIMITS.maxApprovalGrantSeconds)) return "grant_seconds";
  if (!intIn(s.pause_seconds, LIMITS.maxApprovalPauseSeconds)) return "pause_seconds";
  if (s.decision === "deny" && s.grant_seconds !== 0) return "grant_seconds";
  if (s.decision === "approve" && s.pause_seconds !== 0) return "pause_seconds";
  const trust = s.trust_seconds ?? 0;
  if (!intIn(trust, LIMITS.maxAgentTrustSeconds)) return "trust_seconds";
  if (trust !== 0 && (s.decision !== "approve" || s.grant_seconds !== 0)) return "trust_seconds";
  if (!intIn(s.decided_at, Number.MAX_SAFE_INTEGER)) return "decided_at";
  return null;
}

/**
 * Exactly the signed fields: the ten statement fields plus `trust_seconds` when it is not 0
 * (crypto-spec §15.11). Dropping `trust_seconds` would break the signature of a trust answer.
 */
export function approvalSigningStatement(s: ApprovalAnswerStatement): CanonicalValue {
  return {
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
    ...((s.trust_seconds ?? 0) !== 0 ? { trust_seconds: s.trust_seconds as number } : {}),
  };
}
