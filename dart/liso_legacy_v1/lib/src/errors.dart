/// Base class for all errors raised by the legacy decoder. Messages never
/// contain key material or plaintext.
sealed class LegacyException implements Exception {
  const LegacyException(this.message);

  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// Decryption failed (wrong key, wrong file, or corrupted data).
final class LegacyDecryptException extends LegacyException {
  const LegacyDecryptException(super.message);
}

/// The key does not match the Hive box (no frame passes its CRC).
final class LegacyWrongKeyException extends LegacyException {
  const LegacyWrongKeyException(super.message);
}

/// The input is not in a v1 format this package understands.
final class LegacyFormatException extends LegacyException {
  const LegacyFormatException(super.message);
}

/// A Keystore V3 file could not be unlocked (bad password or MAC mismatch).
final class LegacyKeystoreException extends LegacyException {
  const LegacyKeystoreException(super.message);
}
