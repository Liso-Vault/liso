import 'dart:typed_data';

import 'encoding.dart';
import 'hash.dart';
import 'signing.dart';

const infoRecoveryKek = 'liso/v2/recovery-kek';
const infoRecoveryAuth = 'liso/v2/recovery-auth';
const infoRecord = 'liso/v2/record';
const infoFileWrap = 'liso/v2/file-wrap';
const infoCipherTool = 'liso/v2/cipher-tool';
const infoPasskeyKek = 'liso/v2/passkey-kek';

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

/// Passkey KEK = HKDF-SHA256(prf_output, "liso/v2/passkey-kek") (SPEC §4.6).
Uint8List derivePasskeyKek(Uint8List prfOutput) {
  requireLength(prfOutput, 32, 'prfOutput');
  return hkdfSha256(prfOutput, infoPasskeyKek);
}
