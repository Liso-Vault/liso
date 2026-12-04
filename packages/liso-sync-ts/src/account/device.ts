// SPDX-License-Identifier: Apache-2.0
/**
 * Dual-seed device keypair (SPEC §10.3):
 * `DeviceSeed v2 = 0x02 ‖ ed25519_seed(32) ‖ mldsa65_seed(32)` (65 bytes).
 */
import {
  concatBytes,
  LisoCryptoError,
  MLDSA65_SEED_BYTES,
  mldsa65KeyPairFromSeed,
  mldsa65Sign,
  randomBytes,
  signDetached,
  signingKeyPairFromSeed,
} from "@liso/crypto-ts";
import type { StorageAdapter } from "../storage/types.js";

export const DEVICE_SEED_VERSION = 0x02;
export const DEVICE_SEED_LENGTH = 1 + 32 + MLDSA65_SEED_BYTES; // 65 bytes

export interface DeviceKeyPair {
  /** 65-byte DeviceSeed v2 (`0x02 ‖ ed25519_seed(32) ‖ mldsa65_seed(32)`). */
  seed: Uint8Array;
  /** 32-byte Ed25519 public key. */
  publicKey: Uint8Array;
  /** 64-byte libsodium Ed25519 secret key. */
  secretKey: Uint8Array;
  /** 1952-byte ML-DSA-65 public key. */
  pqPublicKey: Uint8Array;
  /** 4032-byte ML-DSA-65 secret key. */
  pqSecretKey: Uint8Array;
}

export function encodeDeviceSeed(edSeed: Uint8Array, pqSeed: Uint8Array): Uint8Array {
  if (edSeed.length !== 32 || pqSeed.length !== MLDSA65_SEED_BYTES) {
    throw new LisoCryptoError("invalid_argument", "device seeds must be 32 bytes each");
  }
  return concatBytes(Uint8Array.of(DEVICE_SEED_VERSION), edSeed, pqSeed);
}

export function decodeDeviceSeed(bytes: Uint8Array): { edSeed: Uint8Array; pqSeed: Uint8Array } {
  if (bytes.length === 32) {
    throw new LisoCryptoError("unsupported", "legacy v1 device seed (32 bytes)");
  }
  if (bytes.length < 1) {
    throw new LisoCryptoError("malformed", "device seed too short");
  }
  if (bytes[0] !== DEVICE_SEED_VERSION) {
    throw new LisoCryptoError("unsupported", `device seed version ${bytes[0]}`);
  }
  if (bytes.length !== DEVICE_SEED_LENGTH) {
    throw new LisoCryptoError("malformed", `device seed length ${bytes.length}`);
  }
  return {
    edSeed: bytes.slice(1, 33),
    pqSeed: bytes.slice(33, 65),
  };
}

export function deviceKeyPairFromSeed(deviceSeed: Uint8Array): DeviceKeyPair {
  const { edSeed, pqSeed } = decodeDeviceSeed(deviceSeed);
  try {
    const ed = signingKeyPairFromSeed(edSeed);
    const pq = mldsa65KeyPairFromSeed(pqSeed);
    ed.seed.fill(0);
    pq.seed.fill(0);
    return {
      seed: Uint8Array.from(deviceSeed),
      publicKey: ed.publicKey,
      secretKey: ed.secretKey,
      pqPublicKey: pq.publicKey,
      pqSecretKey: pq.secretKey,
    };
  } finally {
    edSeed.fill(0);
    pqSeed.fill(0);
  }
}

export function generateDeviceKeyPair(): DeviceKeyPair {
  const edSeed = randomBytes(32);
  const pqSeed = randomBytes(MLDSA65_SEED_BYTES);
  const seed = encodeDeviceSeed(edSeed, pqSeed);
  edSeed.fill(0);
  pqSeed.fill(0);
  try {
    return deviceKeyPairFromSeed(seed);
  } finally {
    seed.fill(0);
  }
}

export function wipeDeviceKeyPair(kp: DeviceKeyPair): void {
  kp.seed.fill(0);
  kp.secretKey.fill(0);
  kp.pqSecretKey.fill(0);
}

/** Both halves of a hybrid device signature over the same `signingBytes(purpose, statement)`. */
export interface DeviceSignatures {
  /** 64-byte Ed25519 signature. */
  signature: Uint8Array;
  /** ML-DSA-65 signature (hedged). */
  pqSignature: Uint8Array;
}

/**
 * A device's hybrid signing identity without exposing its secret keys. The default
 * implementation (`seedDeviceSigner`) holds libsodium/ML-DSA secret keys in memory; hosts can
 * supply one backed by a platform keystore (e.g. a non-extractable WebCrypto `CryptoKey`).
 * Ed25519 is deterministic (RFC 8032), so any correct backend yields byte-identical signatures.
 */
export interface DeviceSigner {
  /** 32-byte raw Ed25519 public key. */
  readonly publicKey: Uint8Array;
  /** 1952-byte ML-DSA-65 public key. */
  readonly pqPublicKey: Uint8Array;
  sign(message: Uint8Array): Promise<DeviceSignatures>;
  /** Wipes any secret material held in memory. Idempotent. */
  dispose(): void;
}

/** A `DeviceSigner` over copies of a dual-seed keypair's secret keys (the default path). */
export function seedDeviceSigner(kp: DeviceKeyPair): DeviceSigner {
  const secretKey = Uint8Array.from(kp.secretKey);
  const pqSecretKey = Uint8Array.from(kp.pqSecretKey);
  let disposed = false;
  return {
    publicKey: Uint8Array.from(kp.publicKey),
    pqPublicKey: Uint8Array.from(kp.pqPublicKey),
    async sign(message) {
      if (disposed) throw new LisoCryptoError("invalid_argument", "device signer disposed");
      return {
        signature: signDetached(message, secretKey),
        pqSignature: mldsa65Sign(message, pqSecretKey),
      };
    },
    dispose() {
      disposed = true;
      secretKey.fill(0);
      pqSecretKey.fill(0);
    },
  };
}

/**
 * Injectable device key storage (Audit E1b). When `LisoVaultOptions.deviceKeyStore` is set, new
 * device keys come from `create`; the account state then records `device_key: kind` instead of a
 * `device_seed`. Keys live in the vault's own `StorageAdapter` so `signOut()`/revocation (which
 * clear it) also delete them.
 */
export interface DeviceKeyStore {
  /** Saved as `AccountState.device_key`; must match on `load`. */
  readonly kind: string;
  /**
   * Generates and persists a new device key for `deviceId`. Returns null when this platform or
   * storage cannot hold such a key; the engine then uses the dual-seed path.
   */
  create(storage: StorageAdapter, deviceId: string): Promise<DeviceSigner | null>;
  /** Loads the key saved by `create` (throws when missing). */
  load(storage: StorageAdapter, deviceId: string): Promise<DeviceSigner>;
  /** Deletes the saved key (enrollment failed before the account state was saved). */
  remove(storage: StorageAdapter, deviceId: string): Promise<void>;
}
