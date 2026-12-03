/// Error codes shared with the TypeScript implementation and the spec vectors.
enum LisoErrorCode {
  malformed('malformed'),
  unsupported('unsupported'),
  authFailed('auth_failed'),
  truncated('truncated'),
  tooLarge('too_large'),
  invalidMnemonic('invalid_mnemonic'),
  invalidChecksum('invalid_checksum'),
  invalidArgument('invalid_argument');

  const LisoErrorCode(this.wire);

  /// The code as written in SPEC.md and the vectors (e.g. `auth_failed`).
  final String wire;
}

/// Thrown by every liso_crypto operation that fails.
class LisoCryptoException implements Exception {
  LisoCryptoException(this.code, [this.message]);

  final LisoErrorCode code;
  final String? message;

  @override
  String toString() => message == null
      ? 'LisoCryptoException(${code.wire})'
      : 'LisoCryptoException(${code.wire}: $message)';
}

Never fail(LisoErrorCode code, [String? message]) =>
    throw LisoCryptoException(code, message);
