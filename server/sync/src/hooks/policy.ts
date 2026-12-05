import type { RegistrationMode } from "@liso/contracts";
import type { Env } from "../env.ts";

/** Rate-limited operations (PLAN §6.3). */
export type RateBucket =
  | "auth"
  | "recovery"
  | "pairing"
  | "registration"
  | "enroll"
  /** Agent approval requests, keyed by account (the AccountDO also enforces an exact cap). */
  | "approval";

export interface RegistrationContext {
  accountId: string;
  mode: RegistrationMode;
  /** True when this account becomes the server admin (setup code accepted). */
  becomesAdmin: boolean;
  ip: string | null;
}

export type PolicyDecision =
  | { allow: true }
  | {
      allow: false;
      code: "registration_closed" | "quota_exceeded" | "forbidden";
      message: string;
      /** Sent to the client as `error.details` (for example `{ reason: "storage_limit" }`). */
      details?: unknown;
    };

/** What a `checkStorage` call charges: record ciphertext (a mutation batch) or a file upload. */
export type StorageKind = "records" | "file";

/** An invite about to be sent; the caller is already known to be a member of the vault. */
export interface MemberAddContext {
  accountId: string;
  vaultId: string;
  inviteeAccountId: string;
  role: string;
  /** Active or invited members other than the owner and this invitee. */
  otherMembers: number;
}

/** A trusted contact about to be named for emergency access (grantor is `accountId`). */
export interface EmergencyInviteContext {
  accountId: string;
  granteeAccountId: string;
  /** Trusted contacts the grantor already has, in any state. */
  contacts: number;
}

/**
 * Something that happened on the server, for a deployment that keeps its own counters or
 * notifications. Carries the account id only: never keys, names, devices' details or IPs.
 */
export type ServerEventKind =
  | "account.created"
  | "account.moved"
  | "device.added"
  | "device.revoked"
  | "emergency.invited"
  | "emergency.requested"
  | "emergency.approved"
  | "emergency.rejected";

export interface ServerEvent {
  kind: ServerEventKind;
  accountId: string;
}

/**
 * Hooks a deployment can replace (PLAN §6.8). The self-host default allows everything except
 * what the registration mode forbids; Liso Cloud composes `server/sync` with its own policy.
 */
export interface PolicyHook {
  /** Called after the registration mode checks pass. */
  canRegister(ctx: RegistrationContext, env: Env): Promise<PolicyDecision>;
  canCreateVault(accountId: string, env: Env): Promise<PolicyDecision>;
  /** Called before a mutation batch or file upload adds `bytes` to a vault. */
  checkStorage(
    accountId: string,
    vaultId: string,
    bytes: number,
    env: Env,
    kind?: StorageKind,
  ): Promise<PolicyDecision>;
  /**
   * Called before an invite adds a member to a vault. Optional; a missing hook allows it, so
   * self-hosted servers never limit sharing.
   */
  canAddMember?(ctx: MemberAddContext, env: Env): Promise<PolicyDecision>;
  /**
   * Called before a grantor names an emergency access contact. Optional; a missing hook allows
   * it, so self-hosted servers never gate emergency access.
   */
  canInviteEmergencyContact?(ctx: EmergencyInviteContext, env: Env): Promise<PolicyDecision>;
  /** Returns false when `key` exceeded its budget for `bucket`. */
  rateLimit(bucket: RateBucket, key: string, env: Env): Promise<boolean>;
  /** Opaque entitlements surfaced to clients by the cloud policy; empty for self-host. */
  entitlements(accountId: string, env: Env): Promise<Record<string, unknown>>;
  /**
   * Called once account deletion has removed the server's own rows, so a deployment can erase
   * the rows it keeps per account (billing, quotas, flags). Optional; errors fail the request.
   */
  accountDeleted?(accountId: string, env: Env): Promise<void>;
  /**
   * Told after a request succeeded (see `ServerEventKind`). Optional and off by default: the
   * self-host server records nothing. Runs in the background after the response; errors are
   * ignored and never affect the request.
   */
  onEvent?(event: ServerEvent, env: Env): Promise<void>;
}

const BUCKET_BINDING: Record<RateBucket, keyof Env> = {
  auth: "RL_AUTH",
  recovery: "RL_RECOVERY",
  pairing: "RL_PAIRING",
  registration: "RL_REGISTER",
  enroll: "RL_RECOVERY",
  approval: "RL_APPROVAL",
};

/** Uses the Workers Rate Limiting bindings when configured; set RATE_LIMITS=off to disable. */
export async function bindingRateLimit(
  bucket: RateBucket,
  key: string,
  env: Env,
): Promise<boolean> {
  if (env.RATE_LIMITS === "off") return true;
  const binding = env[BUCKET_BINDING[bucket]] as RateLimit | undefined;
  if (!binding) return true;
  const { success } = await binding.limit({ key: `${bucket}:${key}` });
  return success;
}

export class UnrestrictedSelfHostPolicy implements PolicyHook {
  async canRegister(): Promise<PolicyDecision> {
    return { allow: true };
  }
  async canCreateVault(): Promise<PolicyDecision> {
    return { allow: true };
  }
  async checkStorage(): Promise<PolicyDecision> {
    return { allow: true };
  }
  async canAddMember(_ctx: MemberAddContext, _env: Env): Promise<PolicyDecision> {
    return { allow: true };
  }
  async canInviteEmergencyContact(
    _ctx: EmergencyInviteContext,
    _env: Env,
  ): Promise<PolicyDecision> {
    return { allow: true };
  }
  rateLimit(bucket: RateBucket, key: string, env: Env): Promise<boolean> {
    return bindingRateLimit(bucket, key, env);
  }
  async entitlements(): Promise<Record<string, unknown>> {
    return {};
  }
}
