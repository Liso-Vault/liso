// SPDX-License-Identifier: Apache-2.0
import {
  decodeRecordPlaintext,
  encodeRecordPlaintext,
  type RecordPayload,
  type VaultKind,
} from "@liso/contracts";
import {
  type AccountKeyset,
  decryptRecord,
  deriveFileWrapKey,
  deriveRecordKey,
  encryptRecord,
  uuidToBytes,
  wipeAccountKeyset,
} from "@liso/crypto-ts";
import {
  openPersonalVaultKey,
  openSharedVaultKey,
  type SharedEntrySigner,
} from "../account/bundle.js";
import { syncFail } from "../errors.js";
import { b64, unb64 } from "../util.js";

/** The secrets of an unlocked account. `wipe()` zeroes them (best effort in JS). */
export class UnlockedKeys {
  constructor(
    readonly accountId: string,
    readonly amk: Uint8Array,
    readonly keyset: AccountKeyset,
  ) {}

  wipe(): void {
    this.amk.fill(0);
    wipeAccountKeyset(this.keyset);
  }
}

/** Vault keys per epoch and derived record keys for one vault. */
export class VaultKeyring {
  private readonly recordKeys = new Map<number, Uint8Array>();
  private readonly fileWrapKeys = new Map<number, Uint8Array>();
  readonly vaultIdBytes: Uint8Array;

  constructor(
    readonly vaultId: string,
    readonly kind: VaultKind,
  ) {
    this.vaultIdBytes = uuidToBytes(vaultId);
  }

  /**
   * Opens every sealed epoch key this keyring does not have yet. Bad entries are skipped.
   * `signers` are the identity keys trusted to sign shared vault key entries (default: only this
   * account's own key, SPEC §15.5).
   */
  load(
    keys: UnlockedKeys,
    sealed: Record<string, string>,
    signers?: readonly SharedEntrySigner[],
  ): { opened: number; failed: string[] } {
    let opened = 0;
    const failed: string[] = [];
    for (const [epochStr, s] of Object.entries(sealed)) {
      const epoch = Number(epochStr);
      if (this.recordKeys.has(epoch)) continue;
      try {
        const vk =
          this.kind === "personal"
            ? openPersonalVaultKey(keys.amk, this.vaultIdBytes, s)
            : openSharedVaultKey(
                keys.keyset,
                this.vaultIdBytes,
                epoch,
                s,
                signers ?? [
                  {
                    identityPublicKey: keys.keyset.identityPublicKey,
                    pqIdentityPublicKey: keys.keyset.pqIdentityPublicKey,
                  },
                ],
              );
        this.recordKeys.set(epoch, deriveRecordKey(vk));
        this.fileWrapKeys.set(epoch, deriveFileWrapKey(vk));
        vk.fill(0);
        opened++;
      } catch {
        failed.push(epochStr);
      }
    }
    return { opened, failed };
  }

  /** Installs a raw vault key (just created or rotated locally). */
  setVaultKey(epoch: number, vaultKey: Uint8Array): void {
    this.recordKeys.get(epoch)?.fill(0);
    this.fileWrapKeys.get(epoch)?.fill(0);
    this.recordKeys.set(epoch, deriveRecordKey(vaultKey));
    this.fileWrapKeys.set(epoch, deriveFileWrapKey(vaultKey));
  }

  has(epoch: number): boolean {
    return this.recordKeys.has(epoch);
  }

  get epochs(): number[] {
    return [...this.recordKeys.keys()].sort((a, b) => a - b);
  }

  recordKey(epoch: number): Uint8Array {
    return this.recordKeys.get(epoch) ?? syncFail("no_vault_key", `${this.vaultId} epoch ${epoch}`);
  }

  /** SPEC §2 file-wrap key of an epoch (wraps file DEKs, slot `file-dek`). */
  fileWrapKey(epoch: number): Uint8Array {
    return (
      this.fileWrapKeys.get(epoch) ?? syncFail("no_vault_key", `${this.vaultId} epoch ${epoch}`)
    );
  }

  /** Encrypts a payload as `record_id`/`rev` under `epoch`; returns base64url RecordBlob. */
  encrypt(payload: RecordPayload, recordId: string, epoch: number, rev: number): string {
    const plaintext = encodeRecordPlaintext(payload);
    try {
      return b64(
        encryptRecord({
          recordKey: this.recordKey(epoch),
          vaultId: this.vaultIdBytes,
          recordId: uuidToBytes(recordId),
          recordType: payload.type,
          keyEpoch: epoch,
          rev,
          plaintext,
        }),
      );
    } finally {
      plaintext.fill(0);
    }
  }

  /** Decrypts and decodes a RecordBlob (throws LisoCryptoError / RecordCodecError). */
  decrypt(
    blob: string,
    recordId: string,
    recordType: string,
    epoch: number,
    rev: number,
  ): RecordPayload {
    const plaintext = decryptRecord({
      recordKey: this.recordKey(epoch),
      vaultId: this.vaultIdBytes,
      recordId: uuidToBytes(recordId),
      recordType,
      keyEpoch: epoch,
      rev,
      blob: unb64(blob),
    });
    try {
      return decodeRecordPlaintext(plaintext, recordType);
    } finally {
      plaintext.fill(0);
    }
  }

  wipe(): void {
    for (const k of this.recordKeys.values()) k.fill(0);
    for (const k of this.fileWrapKeys.values()) k.fill(0);
    this.recordKeys.clear();
    this.fileWrapKeys.clear();
  }
}
