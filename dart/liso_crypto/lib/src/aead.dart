import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart' show SodiumException;

import 'encoding.dart';
import 'errors.dart';
import 'sodium_loader.dart';

const aeadKeyBytes = 32;
const aeadNonceBytes = 24;
const aeadTagBytes = 16;

/// XChaCha20-Poly1305-IETF combined mode: returns ct ‖ tag.
Uint8List aeadEncrypt(
  Uint8List key,
  Uint8List nonce,
  Uint8List plaintext,
  Uint8List aad,
) {
  requireLength(key, aeadKeyBytes, 'key');
  requireLength(nonce, aeadNonceBytes, 'nonce');
  return withSecureKey(
    key,
    (k) => sodium.crypto.aeadXChaCha20Poly1305IETF.encrypt(
      message: plaintext,
      nonce: nonce,
      key: k,
      additionalData: aad,
    ),
  );
}

/// Throws `auth_failed` on any authentication failure.
Uint8List aeadDecrypt(
  Uint8List key,
  Uint8List nonce,
  Uint8List ciphertext,
  Uint8List aad,
) {
  requireLength(key, aeadKeyBytes, 'key');
  requireLength(nonce, aeadNonceBytes, 'nonce');
  if (ciphertext.length < aeadTagBytes) {
    fail(LisoErrorCode.malformed, 'ciphertext shorter than tag');
  }
  try {
    return withSecureKey(
      key,
      (k) => sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
        cipherText: ciphertext,
        nonce: nonce,
        key: k,
        additionalData: aad,
      ),
    );
  } on SodiumException {
    fail(LisoErrorCode.authFailed);
  }
}

Uint8List newNonce() => randomBytes(aeadNonceBytes);

/// Random 32-byte symmetric key (AMK, vault key, file DEK).
Uint8List generateKey() => randomBytes(aeadKeyBytes);
