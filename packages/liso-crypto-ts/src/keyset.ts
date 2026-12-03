import { concatBytes, requireLength } from "./encoding.js";
import { fail } from "./errors.js";
import { signingKeyPairFromSeed } from "./signing.js";
import { randomBytes, sodium } from "./sodium.js";

export const KEYSET_VERSION = 0x01;
export const KEYSET_LENGTH = 65;

export interface AccountKeyset {
  identitySeed: Uint8Array;
  identityPublicKey: Uint8Array;
  /** 64-byte libsodium Ed25519 secret key. */
  identitySecretKey: Uint8Array;
  /** 32-byte X25519 secret key. */
  sharingSecretKey: Uint8Array;
  sharingPublicKey: Uint8Array;
}

export function sharingPublicKeyFromSecret(sharingSecretKey: Uint8Array): Uint8Array {
  requireLength(sharingSecretKey, 32, "sharingSecretKey");
  return sodium().crypto_scalarmult_base(sharingSecretKey);
}

export function keysetFromSecrets(
  identitySeed: Uint8Array,
  sharingSecretKey: Uint8Array,
): AccountKeyset {
  const id = signingKeyPairFromSeed(identitySeed);
  return {
    identitySeed: id.seed,
    identityPublicKey: id.publicKey,
    identitySecretKey: id.secretKey,
    sharingSecretKey: Uint8Array.from(sharingSecretKey),
    sharingPublicKey: sharingPublicKeyFromSecret(sharingSecretKey),
  };
}

export function generateAccountKeyset(): AccountKeyset {
  return keysetFromSecrets(randomBytes(32), randomBytes(32));
}

/** SPEC §5: v ‖ identity_seed(32) ‖ sharing_sk(32). Wrap it with slot "keyset". */
export function encodeAccountKeyset(ks: AccountKeyset): Uint8Array {
  return concatBytes(Uint8Array.of(KEYSET_VERSION), ks.identitySeed, ks.sharingSecretKey);
}

export function decodeAccountKeyset(bytes: Uint8Array): AccountKeyset {
  if (bytes.length !== KEYSET_LENGTH) fail("malformed", "keyset length");
  if (bytes[0] !== KEYSET_VERSION) fail("unsupported", "keyset version");
  return keysetFromSecrets(bytes.slice(1, 33), bytes.slice(33, 65));
}
