import 'dart:typed_data';

import 'package:pqcrypto/pqcrypto.dart' show DilithiumParams, MlDsa;

import 'encoding.dart';
import 'errors.dart';
import 'signing.dart';
import 'sodium_loader.dart';

const mldsa65SeedBytes = 32;
const mldsa65PublicKeyBytes = 1952;
const mldsa65SecretKeyBytes = 4032;
const mldsa65SignatureBytes = 3309;

// ML-DSA-65 (FIPS 204): sk = rho(32) || K(32) || tr(64) || s1(5*128) || s2(6*128) || t0(6*416).
// Each 4-bit nibble in s1/s2 encodes eta - c with eta = 4, so valid nibbles are 0..8.
const _s1s2Start = 32 + 32 + 64; // 128
const _s1s2End = _s1s2Start + (5 + 6) * 128; // 1536

void _validateMldsa65SecretKey(Uint8List secretKey) {
  requireLength(secretKey, mldsa65SecretKeyBytes, 'secretKey');
  for (var i = _s1s2Start; i < _s1s2End; i++) {
    final b = secretKey[i];
    if ((b & 0x0f) > 8 || (b >> 4) > 8) {
      fail(LisoErrorCode.invalidArgument, 'malformed ML-DSA-65 secret key');
    }
  }
}

class MlDsa65KeyPair {
  MlDsa65KeyPair({
    required this.seed,
    required this.publicKey,
    required this.secretKey,
  });

  final Uint8List seed;
  final Uint8List publicKey;
  final Uint8List secretKey;
}

class HybridSignature {
  HybridSignature({required this.ed25519, required this.mldsa65});

  final Uint8List ed25519;
  final Uint8List mldsa65;
}

/// Derives an ML-DSA-65 (FIPS 204) keypair from a 32-byte seed.
MlDsa65KeyPair mldsa65KeyPairFromSeed(Uint8List seed) {
  requireLength(seed, mldsa65SeedBytes, 'seed');
  final (pk, sk) = MlDsa.generateKeyPairSeeded(DilithiumParams.mlDsa65, seed);
  return MlDsa65KeyPair(
    seed: Uint8List.fromList(seed),
    publicKey: pk,
    secretKey: sk,
  );
}

/// Generates a fresh random ML-DSA-65 keypair.
MlDsa65KeyPair generateMldsa65KeyPair() =>
    mldsa65KeyPairFromSeed(randomBytes(mldsa65SeedBytes));

/// Pure FIPS 204 ML-DSA-65 signature (empty context).
/// Hedged by default; pass [deterministic] = true ONLY for test vectors.
/// Validates secret-key coefficient ranges and, when [publicKey] is supplied,
/// verifies the produced signature before returning.
Uint8List mldsa65Sign(
  Uint8List message,
  Uint8List secretKey, {
  bool deterministic = false,
  Uint8List? publicKey,
}) {
  _validateMldsa65SecretKey(secretKey);
  final Uint8List sig;
  if (deterministic) {
    sig = MlDsa.signDeterministic(secretKey, message, DilithiumParams.mlDsa65);
  } else {
    // Hedge with libsodium randomness (crypto-spec §0.5 random(n)), not pqcrypto's own source.
    final rnd = randomBytes(32);
    try {
      sig = MlDsa.sign(secretKey, message, DilithiumParams.mlDsa65, rnd: rnd);
    } finally {
      wipe(rnd);
    }
  }
  if (publicKey != null && !mldsa65Verify(sig, message, publicKey)) {
    fail(LisoErrorCode.invalidArgument, 'malformed ML-DSA-65 secret key');
  }
  return sig;
}

/// Pure FIPS 204 ML-DSA-65 verification (empty context). Never throws.
bool mldsa65Verify(
  Uint8List signature,
  Uint8List message,
  Uint8List publicKey,
) {
  if (signature.length != mldsa65SignatureBytes ||
      publicKey.length != mldsa65PublicKeyBytes) {
    return false;
  }
  // Malformed encodings (e.g. bad hint packing) must read as "invalid", never throw (TS parity).
  try {
    return MlDsa.verify(publicKey, message, signature, DilithiumParams.mlDsa65);
  } on Object {
    return false;
  }
}

/// Produces a hybrid Ed25519 + ML-DSA-65 detached signature pair.
HybridSignature hybridSign(
  Uint8List message,
  Uint8List edSecretKey,
  Uint8List pqSecretKey, {
  bool deterministic = false,
  Uint8List? pqPublicKey,
}) => HybridSignature(
  ed25519: signDetached(message, edSecretKey),
  mldsa65: mldsa65Sign(
    message,
    pqSecretKey,
    deterministic: deterministic,
    publicKey: pqPublicKey,
  ),
);

/// Verifies BOTH Ed25519 and ML-DSA-65 signatures; returns true only if both verify.
bool hybridVerify(
  HybridSignature sig,
  Uint8List message,
  Uint8List edPublicKey,
  Uint8List pqPublicKey,
) {
  final edOk = verifyDetached(sig.ed25519, message, edPublicKey);
  final pqOk = mldsa65Verify(sig.mldsa65, message, pqPublicKey);
  return edOk && pqOk;
}
