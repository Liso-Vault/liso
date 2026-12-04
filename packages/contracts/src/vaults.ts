import { z } from "zod";
import {
  AccountId,
  B64Url,
  Counter,
  DeviceId,
  Ed25519Signature,
  Epoch,
  FileId,
  LIMITS,
  MlDsa65Signature,
  MutationId,
  RecordId,
  RecordType,
  TimestampMs,
  VaultId,
  VaultRole,
} from "./common.ts";
import { ErrorCode } from "./errors.ts";
import { def } from "./registry.ts";

/** Max base64url length of a record ciphertext. */
const MAX_CT_B64 = Math.ceil((LIMITS.maxRecordCiphertextBytes * 4) / 3);

/** Sealed vault keys keyed by key epoch as a decimal string (`"1"`, `"2"`, ...). Opaque to the server. */
export const SealedKeys = z.record(z.string().regex(/^[1-9][0-9]{0,8}$/), B64Url.min(1).max(8192));
export type SealedKeys = z.infer<typeof SealedKeys>;

export const VaultKind = def("VaultKind", z.enum(["personal", "shared"]));
export type VaultKind = z.infer<typeof VaultKind>;

export const MemberStatus = def(
  "MemberStatus",
  z.enum(["invited", "active", "declined", "left", "removed"]),
);
export type MemberStatus = z.infer<typeof MemberStatus>;

// ---------------------------------------------------------------------------------------------
// Vaults
// ---------------------------------------------------------------------------------------------

/** `POST /v1/vaults`: the creator becomes owner; `sealed_vault_keys` must contain epoch `"1"`. */
export const VaultCreateRequest = def(
  "VaultCreateRequest",
  z.object({ vault_id: VaultId, kind: VaultKind, sealed_vault_keys: SealedKeys }),
);
export type VaultCreateRequest = z.infer<typeof VaultCreateRequest>;

export const VaultSummary = def(
  "VaultSummary",
  z.object({
    vault_id: VaultId,
    kind: VaultKind,
    role: VaultRole,
    status: MemberStatus,
    updated_at: TimestampMs,
  }),
);
export type VaultSummary = z.infer<typeof VaultSummary>;

export const VaultListResponse = def(
  "VaultListResponse",
  z.object({ vaults: z.array(VaultSummary) }),
);
export type VaultListResponse = z.infer<typeof VaultListResponse>;

export const VaultDetail = def(
  "VaultDetail",
  z.object({
    vault_id: VaultId,
    kind: VaultKind,
    owner_account_id: AccountId,
    current_epoch: Epoch,
    seq: Counter,
    my_role: VaultRole,
    my_sealed_vault_keys: SealedKeys,
    created_at: TimestampMs,
  }),
);
export type VaultDetail = z.infer<typeof VaultDetail>;

export const MemberInfo = def(
  "MemberInfo",
  z.object({
    account_id: AccountId,
    role: VaultRole,
    status: MemberStatus,
    invited_by: AccountId.nullable(),
    invite_sig: Ed25519Signature.nullable(),
    pq_invite_sig: MlDsa65Signature.nullable(),
    invite_created_at: TimestampMs.nullable(),
    /** Only present on the caller's own row. */
    sealed_vault_keys: SealedKeys.optional(),
    updated_at: TimestampMs,
  }),
);
export type MemberInfo = z.infer<typeof MemberInfo>;

export const VaultMembersResponse = def(
  "VaultMembersResponse",
  z.object({ vault_id: VaultId, current_epoch: Epoch, members: z.array(MemberInfo) }),
);
export type VaultMembersResponse = z.infer<typeof VaultMembersResponse>;

// ---------------------------------------------------------------------------------------------
// Invites
// ---------------------------------------------------------------------------------------------

/** Signed by the inviter's identity key with purpose `vault_invite`. */
export const VaultInviteStatement = def(
  "VaultInviteStatement",
  z.object({
    vault_id: VaultId,
    inviter_account_id: AccountId,
    invitee_account_id: AccountId,
    role: VaultRole,
    sealed_vault_keys: SealedKeys,
    created_at: TimestampMs,
  }),
);
export type VaultInviteStatement = z.infer<typeof VaultInviteStatement>;

/** `POST /v1/vaults/:vault_id/invites`. `sealed_vault_keys` are `crypto_box_seal`ed to the invitee's sharing key, one per epoch. */
export const VaultInviteRequest = def(
  "VaultInviteRequest",
  z.object({
    invitee_account_id: AccountId,
    role: VaultRole,
    sealed_vault_keys: SealedKeys,
    created_at: TimestampMs,
    invite_sig: Ed25519Signature,
    pq_invite_sig: MlDsa65Signature,
  }),
);
export type VaultInviteRequest = z.infer<typeof VaultInviteRequest>;

/** An invite as delivered to the invitee (inbox and `invite` socket event). */
export const VaultInvite = def(
  "VaultInvite",
  z.object({
    vault_id: VaultId,
    kind: VaultKind,
    inviter_account_id: AccountId,
    invitee_account_id: AccountId,
    role: VaultRole,
    sealed_vault_keys: SealedKeys,
    created_at: TimestampMs,
    invite_sig: Ed25519Signature,
    pq_invite_sig: MlDsa65Signature,
  }),
);
export type VaultInvite = z.infer<typeof VaultInvite>;

export const InviteListResponse = def(
  "InviteListResponse",
  z.object({ invites: z.array(VaultInvite) }),
);
export type InviteListResponse = z.infer<typeof InviteListResponse>;

/**
 * Key epoch rotation: `new_epoch` must be `current_epoch + 1`, and `sealed_vault_keys` must hold
 * the new epoch's key sealed for every remaining active member (account_id -> sealed key).
 * Pending invites are cancelled by a rotation and must be re-sent.
 */
export const KeyRotation = def(
  "KeyRotation",
  z.object({
    new_epoch: Epoch,
    sealed_vault_keys: z.record(AccountId, B64Url.min(1).max(8192)),
  }),
);
export type KeyRotation = z.infer<typeof KeyRotation>;

/** `POST /v1/vaults/:vault_id/members/:account_id/remove`: removal always rotates the key epoch. */
export const MemberRemoveRequest = def("MemberRemoveRequest", z.object({ rotation: KeyRotation }));
export type MemberRemoveRequest = z.infer<typeof MemberRemoveRequest>;

/** `POST /v1/vaults/:vault_id/rotate`. */
export const VaultRotateRequest = def("VaultRotateRequest", z.object({ rotation: KeyRotation }));
export type VaultRotateRequest = z.infer<typeof VaultRotateRequest>;

/** `POST /v1/vaults/:vault_id/members/:account_id/role`. Setting `owner` transfers ownership (caller becomes admin). */
export const MemberRoleRequest = def("MemberRoleRequest", z.object({ role: VaultRole }));
export type MemberRoleRequest = z.infer<typeof MemberRoleRequest>;

// ---------------------------------------------------------------------------------------------
// Records, mutations, change feed
// ---------------------------------------------------------------------------------------------

export const VaultRecord = def(
  "VaultRecord",
  z.object({
    record_id: RecordId,
    record_type: RecordType,
    rev: Counter,
    seq: Counter,
    key_epoch: Epoch,
    /** null for tombstones. */
    ciphertext: B64Url.max(MAX_CT_B64).nullable(),
    updated_by_device: DeviceId,
    updated_at: TimestampMs,
    deleted_at: TimestampMs.nullable(),
  }),
);
export type VaultRecord = z.infer<typeof VaultRecord>;

/**
 * One write. `expected_rev` is 0 to create. Exactly one of `ciphertext` or `delete: true`.
 * `key_epoch` must equal the vault's current epoch. `file_ids` commits pending uploads that
 * this record (a file manifest) references.
 */
export const Mutation = def(
  "Mutation",
  z.object({
    mutation_id: MutationId,
    record_id: RecordId,
    record_type: RecordType,
    expected_rev: Counter,
    key_epoch: Epoch,
    ciphertext: B64Url.min(1).max(MAX_CT_B64).optional(),
    delete: z.literal(true).optional(),
    file_ids: z.array(FileId).max(64).optional(),
  }),
);
export type Mutation = z.infer<typeof Mutation>;

export const MutationBatchRequest = def(
  "MutationBatchRequest",
  z.object({ mutations: z.array(Mutation).min(1).max(LIMITS.maxMutationsPerBatch) }),
);
export type MutationBatchRequest = z.infer<typeof MutationBatchRequest>;

export const MutationStatus = def("MutationStatus", z.enum(["applied", "conflict", "rejected"]));
export type MutationStatus = z.infer<typeof MutationStatus>;

/**
 * `applied`: `record` is the new server record. `conflict`: `record` is the current server
 * record (null if it does not exist). `rejected`: `error` says why. `replayed` is true when
 * the result comes from an earlier attempt with the same `mutation_id`.
 */
export const MutationResult = def(
  "MutationResult",
  z.object({
    mutation_id: MutationId,
    record_id: RecordId,
    status: MutationStatus,
    record: VaultRecord.nullable(),
    error: ErrorCode.nullable(),
    replayed: z.boolean(),
  }),
);
export type MutationResult = z.infer<typeof MutationResult>;

/** HTTP 200 when every mutation applied (or replayed), 409 when any conflicted or was rejected. */
export const MutationBatchResponse = def(
  "MutationBatchResponse",
  z.object({ vault_id: VaultId, seq: Counter, results: z.array(MutationResult) }),
);
export type MutationBatchResponse = z.infer<typeof MutationBatchResponse>;

/** `GET /v1/vaults/:vault_id/changes?since=<seq>&limit=<n>`; tombstones included. */
export const ChangesResponse = def(
  "ChangesResponse",
  z.object({
    vault_id: VaultId,
    records: z.array(VaultRecord),
    next_since: Counter,
    has_more: z.boolean(),
    current_seq: Counter,
    current_epoch: Epoch,
  }),
);
export type ChangesResponse = z.infer<typeof ChangesResponse>;

export const RecordResponse = def("RecordResponse", z.object({ record: VaultRecord }));
export type RecordResponse = z.infer<typeof RecordResponse>;

export const RecordRevision = def(
  "RecordRevision",
  z.object({
    record_id: RecordId,
    rev: Counter,
    key_epoch: Epoch,
    ciphertext: B64Url.nullable(),
    updated_by_device: DeviceId,
    created_at: TimestampMs,
  }),
);
export type RecordRevision = z.infer<typeof RecordRevision>;

/** Newest first; the server keeps the last 20 revisions per record, max 90 days. */
export const RevisionListResponse = def(
  "RevisionListResponse",
  z.object({ record_id: RecordId, revisions: z.array(RecordRevision) }),
);
export type RevisionListResponse = z.infer<typeof RevisionListResponse>;
