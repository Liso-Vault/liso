import 'dart:typed_data';

import 'aead.dart';
import 'argon2.dart';
import 'derive.dart';
import 'encoding.dart';
import 'errors.dart';

const wrapVersion = 0x01;
const wrapAlgXChaCha20Poly1305 = 0x01;

/// Registered slot types (SPEC §4.2).
const slotRecovery = 'recovery';
const slotPassword = 'password';
const slotBiometric = 'biometric';
const slotPin = 'pin';
const slotPasskey = 'passkey';
const slotKeyset = 'keyset';
const slotVaultKey = 'vault-key';
const slotFileDek = 'file-dek';

final _slotRe = RegExp(r'^[a-z0-9-]{1,32}$');

class WrappedKeyHeader {
  WrappedKeyHeader({
    required this.v,
    required this.alg,
    required this.kid,
    required this.length,
  });

  final int v;
  final int alg;
  final String kid;

  /// Header length in bytes (3 + kid length).
  final int length;
}

Uint8List _encodeHeader(String kid) {
  if (!isPrintableAscii(kid, 1, 64)) {
    fail(
      LisoErrorCode.invalidArgument,
      'kid must be 1..64 printable ASCII bytes',
    );
  }
  final k = utf8Bytes(kid);
  return concatBytes([
    Uint8List.fromList([wrapVersion, wrapAlgXChaCha20Poly1305, k.length]),
    k,
  ]);
}

WrappedKeyHeader parseWrappedKeyHeader(Uint8List wrapped) {
  if (wrapped.length < 3) {
    fail(LisoErrorCode.malformed, 'wrapped key too short');
  }
  final v = wrapped[0];
  final alg = wrapped[1];
  final kidLen = wrapped[2];
  if (v != wrapVersion) fail(LisoErrorCode.unsupported, 'wrap version');
  if (alg != wrapAlgXChaCha20Poly1305) {
    fail(LisoErrorCode.unsupported, 'wrap algorithm');
  }
  if (kidLen < 1 || kidLen > 64 || wrapped.length < 3 + kidLen) {
    fail(LisoErrorCode.malformed, 'kid length');
  }
  final kid = fromUtf8(Uint8List.sublistView(wrapped, 3, 3 + kidLen));
  if (!isPrintableAscii(kid, 1, 64)) {
    fail(LisoErrorCode.malformed, 'kid characters');
  }
  return WrappedKeyHeader(v: v, alg: alg, kid: kid, length: 3 + kidLen);
}

Uint8List _wrapAad(Uint8List header, String slotType, Uint8List scopeId) {
  if (!_slotRe.hasMatch(slotType)) {
    fail(LisoErrorCode.invalidArgument, 'slotType');
  }
  requireLength(scopeId, 16, 'scopeId');
  return encodeTuple(['liso/v2/key-wrap', header, slotType, scopeId]);
}

/// SPEC §4.1: v ‖ alg ‖ kid_len ‖ kid ‖ nonce(24) ‖ ct ‖ tag.
/// [nonce] is for test vectors only; omit it to use a random nonce.
Uint8List wrapKey({
  required Uint8List wrappingKey,
  required Uint8List key,
  required String kid,
  required String slotType,
  required Uint8List scopeId,
  Uint8List? nonce,
}) {
  if (key.isEmpty || key.length > 1024) {
    fail(LisoErrorCode.invalidArgument, 'key length');
  }
  final header = _encodeHeader(kid);
  final n = nonce ?? newNonce();
  final aad = _wrapAad(header, slotType, scopeId);
  return concatBytes([header, n, aeadEncrypt(wrappingKey, n, key, aad)]);
}

Uint8List unwrapKey({
  required Uint8List wrappingKey,
  required Uint8List wrapped,
  required String slotType,
  required Uint8List scopeId,
}) {
  final h = parseWrappedKeyHeader(wrapped);
  final body = Uint8List.sublistView(wrapped, h.length);
  if (body.length < 24 + 16 + 1) {
    fail(LisoErrorCode.malformed, 'wrapped key too short');
  }
  final aad = _wrapAad(
    Uint8List.sublistView(wrapped, 0, h.length),
    slotType,
    scopeId,
  );
  return aeadDecrypt(
    wrappingKey,
    Uint8List.sublistView(body, 0, 24),
    Uint8List.sublistView(body, 24),
    aad,
  );
}

// ---------------------------------------------------------------- password slot

const passwordSlotVersion = 0x01;

/// SPEC §4.3: v ‖ KdfParams(26) ‖ WrappedKey (slot "password", kid "pkek").
Uint8List createPasswordSlot({
  required Object password,
  required Uint8List amk,
  required Uint8List accountId,
  required KdfParams params,
  Uint8List? nonce,
  bool allowWeakForTesting = false,
}) {
  requireLength(amk, 32, 'amk');
  if (!allowWeakForTesting) assertWriterKdfParams(params);
  final kek = deriveArgon2idKey(password, params);
  try {
    final wrapped = wrapKey(
      wrappingKey: kek,
      key: amk,
      kid: 'pkek',
      slotType: slotPassword,
      scopeId: accountId,
      nonce: nonce,
    );
    return concatBytes([
      Uint8List.fromList([passwordSlotVersion]),
      encodeKdfParams(params),
      wrapped,
    ]);
  } finally {
    kek.fillRange(0, kek.length, 0);
  }
}

class ParsedPasswordSlot {
  ParsedPasswordSlot(this.params, this.wrapped);

  final KdfParams params;
  final Uint8List wrapped;
}

ParsedPasswordSlot parsePasswordSlot(Uint8List slot) {
  if (slot.length < 1 + kdfParamsLength + 3) {
    fail(LisoErrorCode.malformed, 'password slot too short');
  }
  if (slot[0] != passwordSlotVersion) {
    fail(LisoErrorCode.unsupported, 'password slot version');
  }
  final params = decodeKdfParams(
    Uint8List.sublistView(slot, 1, 1 + kdfParamsLength),
  );
  return ParsedPasswordSlot(
    params,
    Uint8List.sublistView(slot, 1 + kdfParamsLength),
  );
}

/// Returns the AMK. A wrong password fails with `auth_failed`.
Uint8List openPasswordSlot({
  required Object password,
  required Uint8List slot,
  required Uint8List accountId,
}) {
  final p = parsePasswordSlot(slot);
  assertClientKdfParams(p.params);
  final kek = deriveArgon2idKey(password, p.params);
  try {
    return unwrapKey(
      wrappingKey: kek,
      wrapped: p.wrapped,
      slotType: slotPassword,
      scopeId: accountId,
    );
  } finally {
    kek.fillRange(0, kek.length, 0);
  }
}

// ---------------------------------------------------------------- PIN slot

const pinSlotVersion = 0x01;
final _pinRe = RegExp(r'^[0-9]{4,64}$');

void _requirePin(String pin) {
  if (!_pinRe.hasMatch(pin)) {
    fail(LisoErrorCode.invalidArgument, 'pin must be 4..64 ASCII digits');
  }
}

/// SPEC §4.5: v ‖ KdfParams(26) ‖ WrappedKey (slot "pin", kid "pinkek"). Device-local only:
/// never synced, never sent to a server.
Uint8List createPinSlot({
  required String pin,
  required Uint8List amk,
  required Uint8List accountId,
  required KdfParams params,
  Uint8List? nonce,
}) {
  _requirePin(pin);
  requireLength(amk, 32, 'amk');
  final kek = deriveArgon2idKey(pin, params);
  try {
    final wrapped = wrapKey(
      wrappingKey: kek,
      key: amk,
      kid: 'pinkek',
      slotType: slotPin,
      scopeId: accountId,
      nonce: nonce,
    );
    return concatBytes([
      Uint8List.fromList([pinSlotVersion]),
      encodeKdfParams(params),
      wrapped,
    ]);
  } finally {
    kek.fillRange(0, kek.length, 0);
  }
}

ParsedPasswordSlot parsePinSlot(Uint8List slot) {
  if (slot.length < 1 + kdfParamsLength + 3) {
    fail(LisoErrorCode.malformed, 'pin slot too short');
  }
  if (slot[0] != pinSlotVersion) {
    fail(LisoErrorCode.unsupported, 'pin slot version');
  }
  final params = decodeKdfParams(
    Uint8List.sublistView(slot, 1, 1 + kdfParamsLength),
  );
  return ParsedPasswordSlot(
    params,
    Uint8List.sublistView(slot, 1 + kdfParamsLength),
  );
}

/// Returns the AMK. A wrong PIN fails with `auth_failed`.
Uint8List openPinSlot({
  required String pin,
  required Uint8List slot,
  required Uint8List accountId,
}) {
  _requirePin(pin);
  final p = parsePinSlot(slot);
  final kek = deriveArgon2idKey(pin, p.params);
  try {
    return unwrapKey(
      wrappingKey: kek,
      wrapped: p.wrapped,
      slotType: slotPin,
      scopeId: accountId,
    );
  } finally {
    kek.fillRange(0, kek.length, 0);
  }
}

// ---------------------------------------------------------------- passkey slot

const passkeySlotVersion = 0x01;
const passkeyPrfSaltLength = 32;
const passkeyPrfOutputLength = 32;
const passkeyMaxCredentialIdLength = 1023;
final _rpIdRe = RegExp(r'^[a-z0-9.-]{1,253}$');

class ParsedPasskeySlot {
  ParsedPasskeySlot({
    required this.prfSalt,
    required this.rpId,
    required this.credentialId,
    required this.wrapped,
  });

  /// The `prf.eval.first` input (32 bytes).
  final Uint8List prfSalt;
  final String rpId;
  final Uint8List credentialId;
  final Uint8List wrapped;
}

/// SPEC §4.6: v ‖ prf_salt(32) ‖ u8 rp_id_len ‖ rp_id ‖ u16 cred_id_len ‖ credential_id ‖
/// WrappedKey (slot "passkey", kid "pkkek"). Device-local only: never synced, never sent to a
/// server.
Uint8List createPasskeySlot({
  required Uint8List prfOutput,
  required Uint8List prfSalt,
  required String rpId,
  required Uint8List credentialId,
  required Uint8List amk,
  required Uint8List accountId,
  Uint8List? nonce,
}) {
  requireLength(prfOutput, passkeyPrfOutputLength, 'prfOutput');
  requireLength(prfSalt, passkeyPrfSaltLength, 'prfSalt');
  requireLength(amk, 32, 'amk');
  if (!_rpIdRe.hasMatch(rpId)) fail(LisoErrorCode.invalidArgument, 'rpId');
  if (credentialId.isEmpty ||
      credentialId.length > passkeyMaxCredentialIdLength) {
    fail(LisoErrorCode.invalidArgument, 'credentialId length');
  }
  final kek = derivePasskeyKek(prfOutput);
  try {
    final wrapped = wrapKey(
      wrappingKey: kek,
      key: amk,
      kid: 'pkkek',
      slotType: slotPasskey,
      scopeId: accountId,
      nonce: nonce,
    );
    final rp = utf8Bytes(rpId);
    return concatBytes([
      Uint8List.fromList([passkeySlotVersion]),
      prfSalt,
      Uint8List.fromList([rp.length]),
      rp,
      Uint8List.fromList([
        credentialId.length >> 8,
        credentialId.length & 0xff,
      ]),
      credentialId,
      wrapped,
    ]);
  } finally {
    kek.fillRange(0, kek.length, 0);
  }
}

ParsedPasskeySlot parsePasskeySlot(Uint8List slot) {
  if (slot.length < 1 + passkeyPrfSaltLength + 1) {
    fail(LisoErrorCode.malformed, 'passkey slot too short');
  }
  if (slot[0] != passkeySlotVersion) {
    fail(LisoErrorCode.unsupported, 'passkey slot version');
  }
  var o = 1;
  final prfSalt = Uint8List.sublistView(slot, o, o + passkeyPrfSaltLength);
  o += passkeyPrfSaltLength;
  final rpLen = slot[o];
  o += 1;
  if (rpLen < 1 || slot.length < o + rpLen) {
    fail(LisoErrorCode.malformed, 'rp_id length');
  }
  final rpId = fromUtf8(Uint8List.sublistView(slot, o, o + rpLen));
  if (!_rpIdRe.hasMatch(rpId)) {
    fail(LisoErrorCode.malformed, 'rp_id characters');
  }
  o += rpLen;
  if (slot.length < o + 2) {
    fail(LisoErrorCode.malformed, 'credential id length');
  }
  final cidLen = (slot[o] << 8) | slot[o + 1];
  o += 2;
  if (cidLen < 1 ||
      cidLen > passkeyMaxCredentialIdLength ||
      slot.length < o + cidLen) {
    fail(LisoErrorCode.malformed, 'credential id length');
  }
  final credentialId = Uint8List.sublistView(slot, o, o + cidLen);
  o += cidLen;
  return ParsedPasskeySlot(
    prfSalt: prfSalt,
    rpId: rpId,
    credentialId: credentialId,
    wrapped: Uint8List.sublistView(slot, o),
  );
}

/// Returns the AMK. A PRF output from another credential or salt fails with `auth_failed`.
Uint8List openPasskeySlot({
  required Uint8List prfOutput,
  required Uint8List slot,
  required Uint8List accountId,
}) {
  requireLength(prfOutput, passkeyPrfOutputLength, 'prfOutput');
  final p = parsePasskeySlot(slot);
  final kek = derivePasskeyKek(prfOutput);
  try {
    return unwrapKey(
      wrappingKey: kek,
      wrapped: p.wrapped,
      slotType: slotPasskey,
      scopeId: accountId,
    );
  } finally {
    kek.fillRange(0, kek.length, 0);
  }
}

// ---------------------------------------------------------------- Windows Hello item

const slotWindowsHello = 'windows-hello';
const windowsHelloItemVersion = 0x01;
const windowsHelloChallengeLength = 32;
final Uint8List _windowsHelloScope = Uint8List(16);

class ParsedWindowsHelloItem {
  ParsedWindowsHelloItem({required this.challenge, required this.wrapped});

  /// The bytes the item's Windows Hello KeyCredential signs (32).
  final Uint8List challenge;
  final Uint8List wrapped;
}

/// SPEC §4.7: v ‖ challenge(32) ‖ WrappedKey.
ParsedWindowsHelloItem parseWindowsHelloItem(Uint8List item) {
  if (item.length < 1 + windowsHelloChallengeLength) {
    fail(LisoErrorCode.malformed, 'windows hello item too short');
  }
  if (item[0] != windowsHelloItemVersion) {
    fail(LisoErrorCode.unsupported, 'windows hello item version');
  }
  return ParsedWindowsHelloItem(
    challenge: Uint8List.sublistView(item, 1, 1 + windowsHelloChallengeLength),
    wrapped: Uint8List.sublistView(item, 1 + windowsHelloChallengeLength),
  );
}

/// SPEC §4.7: v ‖ challenge(32) ‖ WrappedKey (slot "windows-hello", kid "whkek", scope 16
/// zero bytes) of a device secret under HKDF(signature). Device-local only.
Uint8List createWindowsHelloItem({
  required Uint8List signature,
  required Uint8List challenge,
  required Uint8List secret,
  Uint8List? nonce,
}) {
  requireLength(challenge, windowsHelloChallengeLength, 'challenge');
  final kek = deriveWindowsHelloKek(signature);
  try {
    return concatBytes([
      Uint8List.fromList([windowsHelloItemVersion]),
      challenge,
      wrapKey(
        wrappingKey: kek,
        key: secret,
        kid: 'whkek',
        slotType: slotWindowsHello,
        scopeId: _windowsHelloScope,
        nonce: nonce,
      ),
    ]);
  } finally {
    kek.fillRange(0, kek.length, 0);
  }
}

/// Returns the secret. A signature from another key or challenge fails with `auth_failed`.
Uint8List openWindowsHelloItem({
  required Uint8List signature,
  required Uint8List item,
}) {
  final kek = deriveWindowsHelloKek(signature);
  try {
    final p = parseWindowsHelloItem(item);
    return unwrapKey(
      wrappingKey: kek,
      wrapped: p.wrapped,
      slotType: slotWindowsHello,
      scopeId: _windowsHelloScope,
    );
  } finally {
    kek.fillRange(0, kek.length, 0);
  }
}

// ---------------------------------------------------------------- recovery slot

/// SPEC §4.4: a WrappedKey (slot "recovery", kid "rkek") of the AMK under the recovery KEK.
Uint8List createRecoverySlot({
  required Uint8List recoveryKek,
  required Uint8List amk,
  required Uint8List accountId,
  Uint8List? nonce,
}) {
  requireLength(amk, 32, 'amk');
  return wrapKey(
    wrappingKey: recoveryKek,
    key: amk,
    kid: 'rkek',
    slotType: slotRecovery,
    scopeId: accountId,
    nonce: nonce,
  );
}

Uint8List openRecoverySlot({
  required Uint8List recoveryKek,
  required Uint8List slot,
  required Uint8List accountId,
}) => unwrapKey(
  wrappingKey: recoveryKek,
  wrapped: slot,
  slotType: slotRecovery,
  scopeId: accountId,
);
