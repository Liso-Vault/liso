import {
  type FileManifestRecord,
  parseRecordPayload,
  RECORD_SCHEMA_VERSIONS,
} from "@liso/contracts";
import { generateKey, ready } from "@liso/crypto-ts";
import { describe, expect, it } from "vitest";
import {
  manifestFolder,
  openFile,
  sealFile,
  updateManifest,
  type VaultKeyring,
} from "../src/index.js";

const FILE_ID = "0193a5b4-1111-7abc-8def-0123456789ab";
const FOLDER = "0193a5c1-0000-7abc-8def-000000000001";
const FOLDER2 = "0193a5c1-0000-7abc-8def-000000000002";

await ready();
const wrapKey = generateKey();
const ring = { fileWrapKey: () => wrapKey } as unknown as VaultKeyring;
const plaintext = new TextEncoder().encode("hello files");

function seal(folderId?: string | null): FileManifestRecord {
  return sealFile({
    ring,
    epoch: 1,
    fileId: FILE_ID,
    plaintext,
    name: "a.txt",
    mime: "text/plain",
    now: 1764662400000,
    ...(folderId !== undefined ? { folderId } : {}),
  }).manifest;
}

describe("file manifests in folders", () => {
  it("writes the current schema and omits folder_id at the root", () => {
    const root = seal();
    expect(root.schema).toBe(RECORD_SCHEMA_VERSIONS.file_manifest);
    expect(root.schema).toBe(2);
    expect("folder_id" in root).toBe(false);
    expect("folder_id" in seal(null)).toBe(false);
    const inFolder = seal(FOLDER);
    expect(inFolder.folder_id).toBe(FOLDER);
    expect(parseRecordPayload(inFolder, "file_manifest")).toEqual(inFolder);
  });

  it("rename and move change only name and folder_id; contents still open", () => {
    const { encrypted, manifest } = sealFile({
      ring,
      epoch: 1,
      fileId: FILE_ID,
      plaintext,
      name: "a.txt",
      mime: "text/plain",
      now: 1,
    });
    const renamed = updateManifest(manifest, { name: "b.txt" });
    expect(renamed).toEqual({ ...manifest, name: "b.txt" });
    const moved = updateManifest(renamed, { folderId: FOLDER });
    expect(moved).toEqual({ ...manifest, name: "b.txt", folder_id: FOLDER });
    expect(updateManifest(moved, { folderId: null })).toEqual(renamed);
    expect(openFile(ring, moved, encrypted)).toEqual(plaintext);
    expect(manifest.name).toBe("a.txt"); // not mutated
    expect(() => updateManifest(manifest, { name: " " })).toThrow(RangeError);
    expect(() => updateManifest(manifest, { name: "x".repeat(256) })).toThrow(RangeError);
  });

  it("upgrades schema 1 manifests on rewrite and drops a null folder_id", () => {
    const { folder_id: _f, ...v1 } = { ...seal(FOLDER), schema: 1 };
    expect(parseRecordPayload(v1, "file_manifest")).toEqual(v1);
    const next = updateManifest(v1 as FileManifestRecord, { name: "c.txt" });
    expect(next.schema).toBe(2);
    expect("folder_id" in next).toBe(false);
    const withNull = { ...seal(), folder_id: null } as FileManifestRecord;
    expect("folder_id" in updateManifest(withNull, {})).toBe(false);
  });

  it("treats missing folders and schema 1 manifests as the root", () => {
    const exists = (id: string) => id === FOLDER;
    expect(manifestFolder(seal(FOLDER), exists)).toBe(FOLDER);
    expect(manifestFolder(seal(FOLDER2), exists)).toBeNull();
    expect(manifestFolder(seal(), exists)).toBeNull();
  });
});
