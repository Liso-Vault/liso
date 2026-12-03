import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart';

import 'errors.dart';

SodiumSumo? _sodium;

/// Loads libsodium (Sumo). Await once before calling any other function.
Future<void> ready() async {
  _sodium ??= await SodiumSumoInit.init();
}

/// The loaded libsodium instance. Throws if [ready] was not awaited.
SodiumSumo get sodium =>
    _sodium ??
    fail(
      LisoErrorCode.invalidArgument,
      'call ready() before using liso_crypto',
    );

/// Cryptographically secure random bytes (libsodium randombytes_buf).
Uint8List randomBytes(int length) => sodium.randombytes.buf(length);

/// Overwrites a buffer with zeros.
void wipe(Uint8List bytes) {
  try {
    bytes.fillRange(0, bytes.length, 0);
  } on UnsupportedError {
    // UnmodifiableUint8ListView (e.g. from platform channel codec): cannot be zeroed in place.
  }
}

/// Runs [body] with [bytes] copied into a libsodium SecureKey, then disposes it.
T withSecureKey<T>(Uint8List bytes, T Function(SecureKey key) body) {
  final key = sodium.secureCopy(bytes);
  try {
    return body(key);
  } finally {
    key.dispose();
  }
}
