import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import {
  IndexedDbStorage,
  MemoryStorage,
  type PendingWrite,
  type StorageAdapter,
  type StoredRecord,
  type StoredVault,
} from "../src/index.js";

const V1 = "0193a5c0-0000-7abc-8def-0000000000a1";
const V2 = "0193a5c0-0000-7abc-8def-0000000000a2";

function vault(id: string, cursor = 0): StoredVault {
  return {
    vault_id: id,
    kind: "personal",
    role: "owner",
    status: "active",
    owner_account_id: null,
    current_epoch: 1,
    sealed_keys: { "1": "AAAA" },
    cursor,
    updated_at: 1,
  };
}

function rec(v: string, id: string, rev: number): StoredRecord {
  return {
    vault_id: v,
    record_id: id,
    record_type: "item",
    rev,
    seq: rev,
    key_epoch: 1,
    ciphertext: "Y3Q",
    updated_by_device: "0193a5c0-0000-7abc-8def-0000000000d1",
    updated_at: 1,
    deleted_at: null,
  };
}

function pend(v: string, id: string, created: number): PendingWrite {
  return {
    vault_id: v,
    record_id: id,
    record_type: "item",
    mutation_id: `m-${id}`,
    expected_rev: 0,
    key_epoch: 1,
    ciphertext: "Y3Q",
    base: null,
    superseded: [],
    attempts: 0,
    created_at: created,
    updated_at: created,
  };
}

function suite(name: string, make: () => StorageAdapter) {
  describe(name, () => {
    it("stores meta, vaults, records and pending writes", async () => {
      const s = make();
      await s.setMeta("account", { a: 1, nested: { b: [1, 2] } });
      expect(await s.getMeta("account")).toEqual({ a: 1, nested: { b: [1, 2] } });
      expect(await s.getMeta("missing")).toBeUndefined();

      await s.putVault(vault(V1));
      await s.commitRemote(vault(V1, 5), [rec(V1, "r1", 1), rec(V1, "r2", 2)]);
      expect((await s.getVault(V1))?.cursor).toBe(5);
      expect((await s.listRecords(V1)).map((r) => r.record_id).sort()).toEqual(["r1", "r2"]);
      expect(await s.getRecord(V1, "r2")).toEqual(rec(V1, "r2", 2));

      await s.putPending(pend(V1, "r3", 20));
      await s.putPending(pend(V1, "r1", 10));
      await s.putVault(vault(V2));
      await s.putPending(pend(V2, "x", 5));
      expect((await s.listPending(V1)).map((p) => p.record_id)).toEqual(["r1", "r3"]);
      expect((await s.listPending()).map((p) => p.record_id)).toEqual(["x", "r1", "r3"]);

      await s.confirmPending(V1, "r1", rec(V1, "r1", 9));
      expect(await s.getPending(V1, "r1")).toBeUndefined();
      expect((await s.getRecord(V1, "r1"))?.rev).toBe(9);

      await s.deleteVault(V1);
      expect(await s.getVault(V1)).toBeUndefined();
      expect(await s.listRecords(V1)).toEqual([]);
      expect(await s.listPending(V1)).toEqual([]);
      expect((await s.listPending()).length).toBe(1);

      await s.deletePending(V2, "x");
      await s.deleteMeta("account");
      expect(await s.getMeta("account")).toBeUndefined();
      await s.setMeta("k", 1);
      await s.clear();
      expect(await s.getMeta("k")).toBeUndefined();
      expect(await s.listVaults()).toEqual([]);
    });

    it("returns copies, not live references", async () => {
      const s = make();
      const v = vault(V1);
      await s.putVault(v);
      v.cursor = 99;
      expect((await s.getVault(V1))?.cursor).toBe(0);
    });
  });
}

suite("MemoryStorage", () => new MemoryStorage());
let n = 0;
suite("IndexedDbStorage (fake-indexeddb)", () =>
  new IndexedDbStorage({ name: `liso-test-${n++}` }));

describe("IndexedDbStorage persistence", () => {
  it("survives closing and reopening the database", async () => {
    const a = new IndexedDbStorage({ name: "liso-persist" });
    await a.putVault(vault(V1, 7));
    await a.setMeta("account", { id: "x" });
    await a.close();
    const b = new IndexedDbStorage({ name: "liso-persist" });
    expect((await b.getVault(V1))?.cursor).toBe(7);
    expect(await b.getMeta("account")).toEqual({ id: "x" });
  });
});
