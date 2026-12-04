// SPDX-License-Identifier: Apache-2.0
/**
 * Non-extractable device keys for browsers (Audit E1b).
 *
 * - Ed25519: a WebCrypto `CryptoKeyPair` generated with `extractable: false`. The private key
 *   never leaves the browser's key store; IndexedDB keeps the `CryptoKey` object by structured
 *   clone, still non-extractable. Ed25519 is deterministic (RFC 8032), so signatures are
 *   byte-identical to libsodium's for the same key and message.
 * - ML-DSA-65: WebCrypto has no ML-DSA, so its 32-byte seed is kept only as AES-256-GCM
 *   ciphertext under a second non-extractable `CryptoKey`. It is decrypted into memory for each
 *   signature and wiped right after.
 *
 * Where WebCrypto Ed25519 is unavailable (`NotSupportedError`), or the storage cannot hold
 * `CryptoKey` objects (e.g. `MemoryStorage`, which JSON-clones), `create` returns null and the
 * engine falls back to the dual-seed path.
 */
import {
  LisoCryptoError,
  MLDSA65_SEED_BYTES,
  mldsa65KeyPairFromSeed,
  mldsa65Sign,
  randomBytes,
  utf8,
} from "@liso/crypto-ts";
import type { StorageAdapter } from "../storage/types.js";
import type { DeviceKeyStore, DeviceSigner } from "./device.js";

/** `StorageAdapter` meta key holding the WebCrypto device key record. */
export const WEBCRYPTO_DEVICE_KEY_META = "device_key";
export const WEBCRYPTO_DEVICE_KEY_KIND = "webcrypto-ed25519-v1";
const GCM_IV_BYTES = 12;

interface StoredWebCryptoDeviceKey {
  v: 1;
  device_id: string;
  ed_private: CryptoKey;
  ed_public: Uint8Array;
  storage_key: CryptoKey;
  pq_public: Uint8Array;
  pq_seed_iv: Uint8Array;
  pq_seed_ct: Uint8Array;
}

const buf = (b: Uint8Array): Uint8Array<ArrayBuffer> => Uint8Array.from(b);

/** AAD binding the wrapped ML-DSA seed to this key format and device. */
function pqSeedAad(deviceId: string): Uint8Array<ArrayBuffer> {
  return buf(utf8(`liso/ext/device-pq-seed/v1\u0000${deviceId}`));
}

function subtleOrNull(): SubtleCrypto | null {
  return (globalThis.crypto as Crypto | undefined)?.subtle ?? null;
}

function isNotSupported(err: unknown): boolean {
  const name = (err as { name?: string } | null)?.name;
  return name === "NotSupportedError";
}

function isCryptoKey(v: unknown): v is CryptoKey {
  return typeof CryptoKey !== "undefined" && v instanceof CryptoKey;
}

function signerFrom(rec: StoredWebCryptoDeviceKey, subtle: SubtleCrypto): DeviceSigner {
  let disposed = false;
  return {
    publicKey: Uint8Array.from(rec.ed_public),
    pqPublicKey: Uint8Array.from(rec.pq_public),
    async sign(message) {
      if (disposed) throw new LisoCryptoError("invalid_argument", "device signer disposed");
      const msg = buf(message);
      const signature = new Uint8Array(await subtle.sign("Ed25519", rec.ed_private, msg));
      const pqSeed = new Uint8Array(
        await subtle.decrypt(
          {
            name: "AES-GCM",
            iv: buf(rec.pq_seed_iv),
            additionalData: pqSeedAad(rec.device_id),
          },
          rec.storage_key,
          buf(rec.pq_seed_ct),
        ),
      );
      let pqSecret: Uint8Array | null = null;
      try {
        const pq = mldsa65KeyPairFromSeed(pqSeed);
        pq.seed.fill(0);
        pqSecret = pq.secretKey;
        return { signature, pqSignature: mldsa65Sign(msg, pqSecret) };
      } finally {
        pqSeed.fill(0);
        pqSecret?.fill(0);
      }
    },
    dispose() {
      // Holds no secret bytes: the CryptoKeys are opaque handles.
      disposed = true;
    },
  };
}

/** `DeviceKeyStore` backed by non-extractable WebCrypto keys in the vault's storage. */
export class WebCryptoDeviceKeyStore implements DeviceKeyStore {
  readonly kind = WEBCRYPTO_DEVICE_KEY_KIND;

  async create(storage: StorageAdapter, deviceId: string): Promise<DeviceSigner | null> {
    const subtle = subtleOrNull();
    if (!subtle) return null;
    let ed: CryptoKeyPair;
    try {
      ed = (await subtle.generateKey({ name: "Ed25519" }, false, [
        "sign",
        "verify",
      ])) as CryptoKeyPair;
    } catch (err) {
      if (isNotSupported(err) || err instanceof TypeError) return null;
      throw err;
    }
    const storageKey = await subtle.generateKey({ name: "AES-GCM", length: 256 }, false, [
      "encrypt",
      "decrypt",
    ]);
    const edPublic = new Uint8Array(await subtle.exportKey("raw", ed.publicKey));
    if (edPublic.length !== 32) throw new LisoCryptoError("malformed", "Ed25519 public key length");
    const pqSeed = randomBytes(MLDSA65_SEED_BYTES);
    let rec: StoredWebCryptoDeviceKey;
    try {
      const pq = mldsa65KeyPairFromSeed(pqSeed);
      pq.seed.fill(0);
      pq.secretKey.fill(0);
      const iv = randomBytes(GCM_IV_BYTES);
      const ct = new Uint8Array(
        await subtle.encrypt(
          { name: "AES-GCM", iv: buf(iv), additionalData: pqSeedAad(deviceId) },
          storageKey,
          buf(pqSeed),
        ),
      );
      rec = {
        v: 1,
        device_id: deviceId,
        ed_private: ed.privateKey,
        ed_public: edPublic,
        storage_key: storageKey,
        pq_public: pq.publicKey,
        pq_seed_iv: iv,
        pq_seed_ct: ct,
      };
    } finally {
      pqSeed.fill(0);
    }
    await storage.setMeta(WEBCRYPTO_DEVICE_KEY_META, rec);
    // Storage that cannot keep CryptoKey objects (JSON-cloning adapters) loses the key: undo and
    // let the engine use the dual-seed path instead.
    const back =
      await storage.getMeta<Partial<StoredWebCryptoDeviceKey>>(WEBCRYPTO_DEVICE_KEY_META);
    if (!back || !isCryptoKey(back.ed_private) || !isCryptoKey(back.storage_key)) {
      await storage.deleteMeta(WEBCRYPTO_DEVICE_KEY_META);
      return null;
    }
    return signerFrom(rec, subtle);
  }

  async load(storage: StorageAdapter, deviceId: string): Promise<DeviceSigner> {
    const subtle = subtleOrNull();
    if (!subtle) throw new LisoCryptoError("unsupported", "WebCrypto unavailable");
    const rec = await storage.getMeta<StoredWebCryptoDeviceKey>(WEBCRYPTO_DEVICE_KEY_META);
    if (
      rec?.v !== 1 ||
      rec.device_id !== deviceId ||
      !isCryptoKey(rec.ed_private) ||
      !isCryptoKey(rec.storage_key)
    ) {
      throw new LisoCryptoError("malformed", "device key missing or for another device");
    }
    return signerFrom(rec, subtle);
  }

  async remove(storage: StorageAdapter, deviceId: string): Promise<void> {
    const rec = await storage.getMeta<{ device_id?: string }>(WEBCRYPTO_DEVICE_KEY_META);
    if (rec && rec.device_id === deviceId) await storage.deleteMeta(WEBCRYPTO_DEVICE_KEY_META);
  }
}
