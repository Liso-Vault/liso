// SPDX-License-Identifier: Apache-2.0
import { type DBSchema, type IDBPDatabase, openDB } from "idb";
import type { PendingWrite, StorageAdapter, StoredRecord, StoredVault } from "./types.js";

interface LisoDB extends DBSchema {
  meta: { key: string; value: { key: string; value: unknown } };
  vaults: { key: string; value: StoredVault };
  records: { key: [string, string]; value: StoredRecord; indexes: { by_vault: string } };
  pending: { key: [string, string]; value: PendingWrite; indexes: { by_vault: string } };
}

export interface IndexedDbStorageOptions {
  /** Database name (default `liso-vault`). Use one per account/server if a host needs several. */
  name?: string;
}

const DB_VERSION = 1;

/**
 * IndexedDB StorageAdapter (extension pages, service workers, web). Holds ciphertext and sync
 * metadata only; values are structured-cloned JSON. Uses the global `indexedDB` (in tests,
 * `import "fake-indexeddb/auto"`).
 */
export class IndexedDbStorage implements StorageAdapter {
  private dbp: Promise<IDBPDatabase<LisoDB>> | null = null;
  private readonly name: string;

  constructor(opts: IndexedDbStorageOptions = {}) {
    this.name = opts.name ?? "liso-vault";
  }

  private db(): Promise<IDBPDatabase<LisoDB>> {
    if (!this.dbp) {
      this.dbp = openDB<LisoDB>(this.name, DB_VERSION, {
        upgrade(db) {
          db.createObjectStore("meta", { keyPath: "key" });
          db.createObjectStore("vaults", { keyPath: "vault_id" });
          const r = db.createObjectStore("records", { keyPath: ["vault_id", "record_id"] });
          r.createIndex("by_vault", "vault_id");
          const p = db.createObjectStore("pending", { keyPath: ["vault_id", "record_id"] });
          p.createIndex("by_vault", "vault_id");
        },
      });
    }
    return this.dbp;
  }

  /** Closes the connection (the next call reopens it). */
  async close(): Promise<void> {
    if (this.dbp) (await this.dbp).close();
    this.dbp = null;
  }

  async getMeta<T>(key: string): Promise<T | undefined> {
    return (await (await this.db()).get("meta", key))?.value as T | undefined;
  }
  async setMeta(key: string, value: unknown): Promise<void> {
    await (await this.db()).put("meta", { key, value: structuredClone(value) });
  }
  async deleteMeta(key: string): Promise<void> {
    await (await this.db()).delete("meta", key);
  }

  async listVaults(): Promise<StoredVault[]> {
    return (await this.db()).getAll("vaults");
  }
  async getVault(vaultId: string): Promise<StoredVault | undefined> {
    return (await this.db()).get("vaults", vaultId);
  }
  async putVault(vault: StoredVault): Promise<void> {
    await (await this.db()).put("vaults", vault);
  }
  async deleteVault(vaultId: string): Promise<void> {
    const tx = (await this.db()).transaction(["vaults", "records", "pending"], "readwrite");
    await tx.objectStore("vaults").delete(vaultId);
    for (const store of ["records", "pending"] as const) {
      const idx = tx.objectStore(store).index("by_vault");
      let cursor = await idx.openCursor(vaultId);
      while (cursor) {
        await cursor.delete();
        cursor = await cursor.continue();
      }
    }
    await tx.done;
  }

  async getRecord(vaultId: string, recordId: string): Promise<StoredRecord | undefined> {
    return (await this.db()).get("records", [vaultId, recordId]);
  }
  async listRecords(vaultId: string): Promise<StoredRecord[]> {
    return (await this.db()).getAllFromIndex("records", "by_vault", vaultId);
  }
  async commitRemote(vault: StoredVault, records: StoredRecord[]): Promise<void> {
    const tx = (await this.db()).transaction(["vaults", "records"], "readwrite");
    const rs = tx.objectStore("records");
    await Promise.all([...records.map((r) => rs.put(r)), tx.objectStore("vaults").put(vault)]);
    await tx.done;
  }

  async getPending(vaultId: string, recordId: string): Promise<PendingWrite | undefined> {
    return (await this.db()).get("pending", [vaultId, recordId]);
  }
  async listPending(vaultId?: string): Promise<PendingWrite[]> {
    const db = await this.db();
    const all =
      vaultId === undefined
        ? await db.getAll("pending")
        : await db.getAllFromIndex("pending", "by_vault", vaultId);
    return all.sort((a, b) => a.created_at - b.created_at);
  }
  async putPending(write: PendingWrite): Promise<void> {
    await (await this.db()).put("pending", write);
  }
  async deletePending(vaultId: string, recordId: string): Promise<void> {
    await (await this.db()).delete("pending", [vaultId, recordId]);
  }
  async confirmPending(vaultId: string, recordId: string, record: StoredRecord): Promise<void> {
    const tx = (await this.db()).transaction(["pending", "records"], "readwrite");
    await Promise.all([
      tx.objectStore("pending").delete([vaultId, recordId]),
      tx.objectStore("records").put(record),
    ]);
    await tx.done;
  }

  async clear(): Promise<void> {
    const tx = (await this.db()).transaction(["meta", "vaults", "records", "pending"], "readwrite");
    await Promise.all([
      tx.objectStore("meta").clear(),
      tx.objectStore("vaults").clear(),
      tx.objectStore("records").clear(),
      tx.objectStore("pending").clear(),
    ]);
    await tx.done;
  }
}
