// SPDX-License-Identifier: Apache-2.0
import type { PendingWrite, StorageAdapter, StoredRecord, StoredVault } from "./types.js";

const k = (v: string, r: string) => `${v}\u0000${r}`;
const clone = <T>(v: T): T => (v === undefined ? v : (JSON.parse(JSON.stringify(v)) as T));

/** In-memory StorageAdapter (tests, CLI one-shots, ephemeral sessions). */
export class MemoryStorage implements StorageAdapter {
  private meta = new Map<string, unknown>();
  private vaults = new Map<string, StoredVault>();
  private records = new Map<string, StoredRecord>();
  private pending = new Map<string, PendingWrite>();

  async getMeta<T>(key: string): Promise<T | undefined> {
    return clone(this.meta.get(key) as T | undefined);
  }
  async setMeta(key: string, value: unknown): Promise<void> {
    this.meta.set(key, clone(value));
  }
  async deleteMeta(key: string): Promise<void> {
    this.meta.delete(key);
  }

  async listVaults(): Promise<StoredVault[]> {
    return [...this.vaults.values()].map(clone);
  }
  async getVault(vaultId: string): Promise<StoredVault | undefined> {
    return clone(this.vaults.get(vaultId));
  }
  async putVault(vault: StoredVault): Promise<void> {
    this.vaults.set(vault.vault_id, clone(vault));
  }
  async deleteVault(vaultId: string): Promise<void> {
    this.vaults.delete(vaultId);
    for (const [key, r] of this.records) if (r.vault_id === vaultId) this.records.delete(key);
    for (const [key, p] of this.pending) if (p.vault_id === vaultId) this.pending.delete(key);
  }

  async getRecord(vaultId: string, recordId: string): Promise<StoredRecord | undefined> {
    return clone(this.records.get(k(vaultId, recordId)));
  }
  async listRecords(vaultId: string): Promise<StoredRecord[]> {
    return [...this.records.values()].filter((r) => r.vault_id === vaultId).map(clone);
  }
  async commitRemote(vault: StoredVault, records: StoredRecord[]): Promise<void> {
    for (const r of records) this.records.set(k(r.vault_id, r.record_id), clone(r));
    this.vaults.set(vault.vault_id, clone(vault));
  }

  async getPending(vaultId: string, recordId: string): Promise<PendingWrite | undefined> {
    return clone(this.pending.get(k(vaultId, recordId)));
  }
  async listPending(vaultId?: string): Promise<PendingWrite[]> {
    return [...this.pending.values()]
      .filter((p) => vaultId === undefined || p.vault_id === vaultId)
      .sort((a, b) => a.created_at - b.created_at)
      .map(clone);
  }
  async putPending(write: PendingWrite): Promise<void> {
    this.pending.set(k(write.vault_id, write.record_id), clone(write));
  }
  async deletePending(vaultId: string, recordId: string): Promise<void> {
    this.pending.delete(k(vaultId, recordId));
  }
  async confirmPending(vaultId: string, recordId: string, record: StoredRecord): Promise<void> {
    this.pending.delete(k(vaultId, recordId));
    this.records.set(k(vaultId, recordId), clone(record));
  }

  async clear(): Promise<void> {
    this.meta.clear();
    this.vaults.clear();
    this.records.clear();
    this.pending.clear();
  }
}
