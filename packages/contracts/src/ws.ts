import { z } from "zod";
import { AgentApprovalOutcome } from "./approvals.ts";
import {
  AccountId,
  Counter,
  DeviceId,
  Epoch,
  TimestampMs,
  Uuid,
  VaultId,
  VaultRole,
} from "./common.ts";
import { ErrorCode } from "./errors.ts";
import { def } from "./registry.ts";
import { VaultInvite, VaultKind, VaultRecord } from "./vaults.ts";

/**
 * Account socket (PLAN §6.3): one hibernated WebSocket per device to its AccountDO at
 * `GET /v1/ws?account_id=<id>&device_id=<id>` (ids are routing only, not credentials).
 * The first client message must be `auth` within 10 s; otherwise the server closes with 4401.
 * Writes go over HTTP; the client only sends `ping` after auth.
 */
export const WS_CLOSE = {
  /** The device was revoked: wipe local data. */
  deviceRevoked: 4001,
  /** Account deleted. */
  accountDeleted: 4004,
  /** Malformed or unexpected message. */
  badMessage: 4400,
  /** Missing, invalid or late `auth`. */
  authFailed: 4401,
  /** Another socket for the same device replaced this one. */
  replaced: 4409,
} as const;

// Client -> server ------------------------------------------------------------------------------

export const WsAuth = def("WsAuth", z.object({ type: z.literal("auth"), token: z.string() }));
export const WsPing = def(
  "WsPing",
  z.object({ type: z.literal("ping"), id: z.string().max(64).optional() }),
);
export const WsClientMessage = def(
  "WsClientMessage",
  z.discriminatedUnion("type", [WsAuth, WsPing]),
);
export type WsClientMessage = z.infer<typeof WsClientMessage>;

// Server -> client ------------------------------------------------------------------------------

export const WsAuthOk = def(
  "WsAuthOk",
  z.object({ type: z.literal("auth_ok"), account_id: AccountId, device_id: DeviceId }),
);
export const WsPong = def(
  "WsPong",
  z.object({ type: z.literal("pong"), id: z.string().optional(), time: TimestampMs }),
);
export const WsError = def(
  "WsError",
  z.object({ type: z.literal("error"), code: ErrorCode, message: z.string() }),
);

/**
 * A vault committed new changes up to `seq`. `records` holds them inline when they fit in
 * 16 KiB; otherwise `pull` is true and the client calls `GET /changes?since=`.
 */
export const VaultChangedEvent = def(
  "VaultChangedEvent",
  z.object({
    type: z.literal("vault_changed"),
    vault_id: VaultId,
    seq: Counter,
    records: z.array(VaultRecord),
    pull: z.boolean(),
  }),
);

export const MembershipChange = def(
  "MembershipChange",
  z.enum([
    "created",
    "invited",
    "joined",
    "declined",
    "left",
    "removed",
    "role_changed",
    "key_rotated",
    "deleted",
  ]),
);
export type MembershipChange = z.infer<typeof MembershipChange>;

export const MembershipChangedEvent = def(
  "MembershipChangedEvent",
  z.object({
    type: z.literal("membership_changed"),
    vault_id: VaultId,
    kind: VaultKind,
    change: MembershipChange,
    /** The member the change is about. */
    account_id: AccountId,
    role: VaultRole.nullable(),
    current_epoch: Epoch,
  }),
);

export const DeviceRevokedEvent = def(
  "DeviceRevokedEvent",
  z.object({ type: z.literal("device_revoked"), device_id: DeviceId, revoked_at: TimestampMs }),
);

export const AccountUpdateField = def(
  "AccountUpdateField",
  z.enum(["bundle", "recovery", "devices", "entitlements"]),
);
export type AccountUpdateField = z.infer<typeof AccountUpdateField>;

export const AccountUpdatedEvent = def(
  "AccountUpdatedEvent",
  z.object({
    type: z.literal("account_updated"),
    bundle_version: Counter,
    fields: z.array(AccountUpdateField),
  }),
);

export const InviteEvent = def(
  "InviteEvent",
  z.object({ type: z.literal("invite"), invite: VaultInvite }),
);

/**
 * An agent approval request is waiting (crypto-spec §15.11). Sent to devices registered for
 * approvals; the device fetches `GET /v1/approvals/:approval_id` and decrypts it after unlock.
 */
export const ApprovalRequestedEvent = def(
  "ApprovalRequestedEvent",
  z.object({
    type: z.literal("approval_requested"),
    approval_id: Uuid,
    expires_at: TimestampMs,
    requester_device_id: DeviceId,
  }),
);

/** An approval request closed: dismiss its sheet or notification. */
export const ApprovalClosedEvent = def(
  "ApprovalClosedEvent",
  z.object({
    type: z.literal("approval_closed"),
    approval_id: Uuid,
    outcome: AgentApprovalOutcome,
    approver_device_id: DeviceId.nullable(),
  }),
);

export const WsServerMessage = def(
  "WsServerMessage",
  z.discriminatedUnion("type", [
    WsAuthOk,
    WsPong,
    WsError,
    VaultChangedEvent,
    MembershipChangedEvent,
    DeviceRevokedEvent,
    AccountUpdatedEvent,
    InviteEvent,
    ApprovalRequestedEvent,
    ApprovalClosedEvent,
  ]),
);
export type WsServerMessage = z.infer<typeof WsServerMessage>;

/** The account events pushed by AccountDO (subset of `WsServerMessage`). */
export type AccountEvent =
  | z.infer<typeof VaultChangedEvent>
  | z.infer<typeof MembershipChangedEvent>
  | z.infer<typeof DeviceRevokedEvent>
  | z.infer<typeof AccountUpdatedEvent>
  | z.infer<typeof InviteEvent>
  | z.infer<typeof ApprovalRequestedEvent>
  | z.infer<typeof ApprovalClosedEvent>;
