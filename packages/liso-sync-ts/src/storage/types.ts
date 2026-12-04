// SPDX-License-Identifier: Apache-2.0
import type { MemberStatus, VaultKind, VaultRecord, VaultRole } from "@liso/contracts";

/**
 * Persistence for the vault engine. Everything stored is ciphertext or non-sensitive sync
 * metadata (PLAN §5.7): record blobs, wrapped/sealed keys, the opaque account bundle, cursors.
 * Plaintext only ever lives in the engine's in-memory index. The one exception is the device
 * signing key in the `device` meta entry (it can mint access tokens, never decrypt data); hosts
 * that have a better place for it (OS keystore) can keep it there and pass it to the engine.
 */
export type StoredRecord = VaultRecord & { vault_id: string };

/** A local write not yet confirmed by the server. */
export interface PendingWrite {
  vault_id: string;
  record_id: string;
  record_type: string;
  mutation_id: string;
  /** Server rev this write is based on (0 = create). */
  expected_rev: number;
  key_epoch: number;
  /** RecordBlob (base64url) encrypted for rev `expected_rev + 1`; null = delete. */
  ciphertext: string | null;
  /** The confirmed server record at `expected_rev` (3-way merge base); null for creates. */
  base: StoredRecord | null;
  /** Earlier attempts replaced by a newer local edit; used to recognise our own lost writes. */
  superseded: { mutation_id: string; ciphertext: string | null }[];
  /** Set once the write was sent at least once. */
  attempts: number;
  created_at: number;
  updated_at: number;
  /** Why the write is parked (e.g. `forbidden`, `schema_too_new`); parked writes are not sent. */
  blocked?: string;
  /** Pending file uploads this write commits (a `file_manifest`), sent as `file_ids`. */
  file_ids?: string[];
}

/** A member's hybrid identity public keys trusted to sign a shared vault's key entries. */
export interface StoredSigner {
  account_id?: string;
  identity_pubkey: string;
  pq_identity_pubkey: string;
  /** True when pinned on first use without explicit Safety Number verification (Audit C6d / D3). */
  unverified?: boolean;
}

export interface StoredVault {
  vault_id: string;
  kind: VaultKind;
  role: VaultRole;
  status: MemberStatus;
  owner_account_id: string | null;
  current_epoch: number;
  /** This account's sealed vault keys by epoch (`"1"`, `"2"`, ...). */
  sealed_keys: Record<string, string>;
  /** Highest change-feed seq applied. */
  cursor: number;
  updated_at: number;
  /**
   * Shared vaults: hybrid identity public keys of other members trusted to sign this
   * vault's key entries (inviter, owner, admins; pinned on first use). Own key is implied.
   */
  signers?: StoredSigner[];
}

export interface StorageAdapter {
  getMeta<T>(key: string): Promise<T | undefined>;
  setMeta(key: string, value: unknown): Promise<void>;
  deleteMeta(key: string): Promise<void>;

  listVaults(): Promise<StoredVault[]>;
  getVault(vaultId: string): Promise<StoredVault | undefined>;
  putVault(vault: StoredVault): Promise<void>;
  /** Removes the vault with all its records and pending writes. */
  deleteVault(vaultId: string): Promise<void>;

  getRecord(vaultId: string, recordId: string): Promise<StoredRecord | undefined>;
  listRecords(vaultId: string): Promise<StoredRecord[]>;
  /** Atomically stores confirmed server records and the vault row (with its new cursor). */
  commitRemote(vault: StoredVault, records: StoredRecord[]): Promise<void>;

  getPending(vaultId: string, recordId: string): Promise<PendingWrite | undefined>;
  listPending(vaultId?: string): Promise<PendingWrite[]>;
  putPending(write: PendingWrite): Promise<void>;
  deletePending(vaultId: string, recordId: string): Promise<void>;
  /** Atomically drops a confirmed pending write and stores the server's record. */
  confirmPending(vaultId: string, recordId: string, record: StoredRecord): Promise<void>;

  /** Wipes everything (device revoked, sign out). */
  clear(): Promise<void>;
}
