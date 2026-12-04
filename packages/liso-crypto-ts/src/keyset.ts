import { concatBytes } from "./encoding.js";
import { fail } from "./errors.js";
import { XWING_SEED_BYTES, xwingKeyPairFromSeed } from "./pq-kem.js";
import { MLDSA65_SEED_BYTES, mldsa65KeyPairFromSeed } from "./pq-sign.js";
import { signingKeyPairFromSeed } from "./signing.js";
import { randomBytes } from "./sodium.js";

export const KEYSET_VERSION = 0x04;
export const KEYSET_LENGTH = 97;

export interface AccountKeyset {
  identitySeed: Uint8Array;
  identityPublicKey: Uint8Array;
  /** 64-byte libsodium Ed25519 secret key. */
  identitySecretKey: Uint8Array;
  /** 32-byte X-Wing seed (= secret key). */
  pqSharingSeed: Uint8Array;
  /** 32-byte X-Wing secret key. */
  pqSharingSecretKey: Uint8Array;
  /** 1216-byte X-Wing public key. */
  pqSharingPublicKey: Uint8Array;
  /** 32-byte ML-DSA-65 seed. */
  pqIdentitySeed: Uint8Array;
  /** 4032-byte ML-DSA-65 secret key. */
  pqIdentitySecretKey: Uint8Array;
  /** 1952-byte ML-DSA-65 public key. */
  pqIdentityPublicKey: Uint8Array;
}

export function keysetFromSecrets(
  identitySeed: Uint8Array,
  pqSharingSeed: Uint8Array,
  pqIdentitySeed: Uint8Array,
): AccountKeyset {
  const id = signingKeyPairFromSeed(identitySeed);
  const pqSh = xwingKeyPairFromSeed(pqSharingSeed);
  const pqId = mldsa65KeyPairFromSeed(pqIdentitySeed);
  return {
    identitySeed: id.seed,
    identityPublicKey: id.publicKey,
    identitySecretKey: id.secretKey,
    pqSharingSeed: pqSh.seed,
    pqSharingSecretKey: pqSh.secretKey,
    pqSharingPublicKey: pqSh.publicKey,
    pqIdentitySeed: pqId.seed,
    pqIdentitySecretKey: pqId.secretKey,
    pqIdentityPublicKey: pqId.publicKey,
  };
}

/** Builds a keyset from buffers this module created, then zeroes them (keysetFromSecrets copies). */
function fromTemporarySecrets(
  identitySeed: Uint8Array,
  pqSharingSeed: Uint8Array,
  pqIdentitySeed: Uint8Array,
): AccountKeyset {
  try {
    return keysetFromSecrets(identitySeed, pqSharingSeed, pqIdentitySeed);
  } finally {
    identitySeed.fill(0);
    pqSharingSeed.fill(0);
    pqIdentitySeed.fill(0);
  }
}

/** Generates a v4 post-quantum AccountKeyset (Ed25519 + X-Wing + ML-DSA-65). */
export function generateAccountKeyset(): AccountKeyset {
  return fromTemporarySecrets(
    randomBytes(32),
    randomBytes(XWING_SEED_BYTES),
    randomBytes(MLDSA65_SEED_BYTES),
  );
}

/** Zeroes every secret of a keyset (best effort in JS). */
export function wipeAccountKeyset(ks: AccountKeyset): void {
  for (const secret of [
    ks.identitySeed,
    ks.identitySecretKey,
    ks.pqSharingSeed,
    ks.pqSharingSecretKey,
    ks.pqIdentitySeed,
    ks.pqIdentitySecretKey,
  ]) {
    secret.fill(0);
  }
}

/** SPEC §5.1: encodes v4 (97 bytes): 0x04 || identity_seed(32) || pq_sharing_seed(32) || pq_id_seed(32). */
export function encodeAccountKeyset(ks: AccountKeyset): Uint8Array {
  return concatBytes(
    Uint8Array.of(KEYSET_VERSION),
    ks.identitySeed,
    ks.pqSharingSeed,
    ks.pqIdentitySeed,
  );
}

export function decodeAccountKeyset(bytes: Uint8Array): AccountKeyset {
  if (bytes.length < 1) fail("malformed", "keyset length");
  if (bytes[0] !== KEYSET_VERSION) fail("unsupported", "keyset version");
  if (bytes.length !== KEYSET_LENGTH) fail("malformed", "keyset length");
  return fromTemporarySecrets(bytes.slice(1, 33), bytes.slice(33, 65), bytes.slice(65, 97));
}
