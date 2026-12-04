import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart' show CryptoPwhashAlgorithm, SecureKey;

import 'encoding.dart';
import 'errors.dart';
import 'sodium_loader.dart';

const kdfAlgArgon2id13 = 0x01;
const kdfParamsLength = 26;
const defaultArgon2MemKib = 65536;
const defaultArgon2Iterations = 3;
const argon2MinMemKib = 8;
const argon2MaxMemKib = 1048576;
const argon2MaxIterations = 10;
const argon2WriterMinMemKib = 65536;
const argon2WriterMinIterations = 2;

/// Client-side DoS cap for Argon2id slots (Audit C4c): 256 MiB, t <= 6.
const argon2ClientMaxMemKib = 262144;
const argon2ClientMaxIterations = 6;

/// Argon2id parameters stored with every password-derived key (SPEC §3).
class KdfParams {
  KdfParams({
    required this.memKib,
    required this.iterations,
    this.parallelism = 1,
    required this.salt,
  });

  /// Fresh params with a random salt; defaults m = 64 MiB, t = 3, p = 1.
  factory KdfParams.generate({
    int memKib = defaultArgon2MemKib,
    int iterations = defaultArgon2Iterations,
  }) {
    final p = KdfParams(
      memKib: memKib,
      iterations: iterations,
      salt: randomBytes(16),
    );
    validateKdfParams(p);
    return p;
  }

  /// Always "argon2id13".
  String get alg => 'argon2id13';

  /// Memory in KiB (libsodium memlimit = memKib * 1024).
  final int memKib;

  /// Passes (libsodium opslimit).
  final int iterations;

  /// Must be 1.
  final int parallelism;

  /// 16-byte salt.
  final Uint8List salt;

  @override
  bool operator ==(Object other) =>
      other is KdfParams &&
      other.memKib == memKib &&
      other.iterations == iterations &&
      other.parallelism == parallelism &&
      bytesEqual(other.salt, salt);

  @override
  int get hashCode => Object.hash(memKib, iterations, parallelism, toHex(salt));
}

void validateKdfParams(KdfParams p) {
  if (p.parallelism != 1) {
    fail(LisoErrorCode.unsupported, 'Argon2 parallelism must be 1');
  }
  if (p.memKib < argon2MinMemKib || p.memKib > argon2MaxMemKib) {
    fail(LisoErrorCode.unsupported, 'Argon2 memory out of range');
  }
  if (p.iterations < 1 || p.iterations > argon2MaxIterations) {
    fail(LisoErrorCode.unsupported, 'Argon2 iterations out of range');
  }
  requireLength(p.salt, 16, 'salt');
}

/// SPEC §3.1 writer floor (Audit C4a): m >= 64 MiB, t >= 2, p = 1.
void assertWriterKdfParams(KdfParams p) {
  validateKdfParams(p);
  if (p.memKib < argon2WriterMinMemKib ||
      p.iterations < argon2WriterMinIterations) {
    fail(
      LisoErrorCode.invalidArgument,
      'Argon2 writer params below spec floor (m >= 65536 KiB, t >= 2)',
    );
  }
}

/// Client-side DoS cap (Audit C4c): rejects m > 256 MiB or t > 6 with `unsupported`.
void assertClientKdfParams(KdfParams p) {
  validateKdfParams(p);
  if (p.memKib > argon2ClientMaxMemKib ||
      p.iterations > argon2ClientMaxIterations) {
    fail(
      LisoErrorCode.unsupported,
      'Argon2 params exceed client memory/iteration cap',
    );
  }
}

/// SPEC §3.1: alg u8 ‖ m_kib u32 ‖ t u32 ‖ p u8 ‖ salt(16).
Uint8List encodeKdfParams(KdfParams p) {
  validateKdfParams(p);
  return concatBytes([
    u8(kdfAlgArgon2id13),
    u32(p.memKib),
    u32(p.iterations),
    u8(p.parallelism),
    p.salt,
  ]);
}

KdfParams decodeKdfParams(Uint8List bytes) {
  if (bytes.length < kdfParamsLength) {
    fail(LisoErrorCode.malformed, 'KDF params too short');
  }
  if (bytes[0] != kdfAlgArgon2id13) {
    fail(LisoErrorCode.unsupported, 'KDF algorithm');
  }
  final p = KdfParams(
    memKib: readU32(bytes, 1),
    iterations: readU32(bytes, 5),
    parallelism: bytes[9],
    salt: Uint8List.fromList(bytes.sublist(10, 26)),
  );
  validateKdfParams(p);
  return p;
}

/// Argon2id v1.3 (libsodium crypto_pwhash), 32-byte output. [password] is a
/// String (UTF-8, not normalized) or raw bytes.
Uint8List deriveArgon2idKey(Object password, KdfParams params) {
  validateKdfParams(params);
  final pw = password is String
      ? utf8Bytes(password)
      : password is Uint8List
      ? password
      : fail(
          LisoErrorCode.invalidArgument,
          'password must be String or Uint8List',
        );
  final SecureKey key;
  try {
    key = sodium.crypto.pwhash.callRaw(
      outLen: 32,
      password: Int8List.view(pw.buffer, pw.offsetInBytes, pw.length),
      salt: params.salt,
      opsLimit: params.iterations,
      memLimit: params.memKib * 1024,
      alg: CryptoPwhashAlgorithm.argon2id13,
    );
  } finally {
    // The UTF-8 copy of a String password is ours; caller-owned bytes are left alone.
    if (password is String) wipe(pw);
  }
  try {
    return key.extractBytes();
  } finally {
    key.dispose();
  }
}
