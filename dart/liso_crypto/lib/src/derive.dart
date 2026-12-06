import 'dart:typed_data';

import 'encoding.dart';
import 'errors.dart';
import 'hash.dart';
import 'pq_sign.dart';
import 'signing.dart';
import 'sodium_loader.dart' show wipe;

const infoRecoveryKek = 'liso/v2/recovery-kek';
const infoRecoveryAuth = 'liso/v2/recovery-auth';
const infoPqRecoveryAuth = 'liso/v3/pq-recovery-auth';
const infoRecord = 'liso/v2/record';
const infoFileWrap = 'liso/v2/file-wrap';
const infoCipherTool = 'liso/v2/cipher-tool';
const infoPasskeyKek = 'liso/v2/passkey-kek';
const infoWindowsHelloKek = 'liso/v2/windows-hello-kek';
const infoAgentApproval = 'liso/v2/agent-approval';

/// Recovery KEK = HKDF-SHA256(seed, info "liso/v2/recovery-kek").
Uint8List deriveRecoveryKek(Uint8List seed) {
  requireLength(seed, 64, 'seed');
  return hkdfSha256(seed, infoRecoveryKek);
}

/// Recovery Auth Key: Ed25519 key pair from HKDF-SHA256(seed, "liso/v2/recovery-auth").
SigningKeyPair deriveRecoveryAuthKeyPair(Uint8List seed) {
  requireLength(seed, 64, 'seed');
  return signingKeyPairFromSeed(hkdfSha256(seed, infoRecoveryAuth));
}

/// PQ Recovery Auth seed: HKDF-SHA256(seed, "liso/v3/pq-recovery-auth").
Uint8List derivePqRecoveryAuthSeed(Uint8List seed) {
  requireLength(seed, 64, 'seed');
  return hkdfSha256(seed, infoPqRecoveryAuth);
}

/// PQ Recovery Auth Key: ML-DSA-65 key pair from HKDF-SHA256(seed, "liso/v3/pq-recovery-auth").
MlDsa65KeyPair derivePqRecoveryAuthKeyPair(Uint8List seed) {
  final pqSeed = derivePqRecoveryAuthSeed(seed);
  try {
    return mldsa65KeyPairFromSeed(pqSeed);
  } finally {
    wipe(pqSeed);
  }
}

/// Record key for one vault key epoch.
Uint8List deriveRecordKey(Uint8List vaultKey) {
  requireLength(vaultKey, 32, 'vaultKey');
  return hkdfSha256(vaultKey, infoRecord);
}

/// Key that wraps per-file DEKs for one vault key epoch.
Uint8List deriveFileWrapKey(Uint8List vaultKey) {
  requireLength(vaultKey, 32, 'vaultKey');
  return hkdfSha256(vaultKey, infoFileWrap);
}

/// Cipher Tool key derived from the Account Master Key.
Uint8List deriveCipherToolKey(Uint8List amk) {
  requireLength(amk, 32, 'amk');
  return hkdfSha256(amk, infoCipherTool);
}

/// Agent approval key = HKDF-SHA256(AMK, "liso/v2/agent-approval") (SPEC §2, §15.11).
Uint8List deriveAgentApprovalKey(Uint8List amk) {
  requireLength(amk, 32, 'amk');
  return hkdfSha256(amk, infoAgentApproval);
}

/// Passkey KEK = HKDF-SHA256(prf_output, "liso/v2/passkey-kek") (SPEC §4.6).
Uint8List derivePasskeyKek(Uint8List prfOutput) {
  requireLength(prfOutput, 32, 'prfOutput');
  return hkdfSha256(prfOutput, infoPasskeyKek);
}

/// Windows Hello KEK = HKDF-SHA256(signature, "liso/v2/windows-hello-kek") (SPEC §4.7).
Uint8List deriveWindowsHelloKek(Uint8List signature) {
  if (signature.length < 64 || signature.length > 1024) {
    fail(LisoErrorCode.invalidArgument, 'signature length');
  }
  return hkdfSha256(signature, infoWindowsHelloKek);
}
