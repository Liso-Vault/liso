import 'dart:typed_data';

import 'encoding.dart';
import 'errors.dart';
import 'sodium_loader.dart';

/// Ed25519 key pair.
class SigningKeyPair {
  SigningKeyPair({
    required this.seed,
    required this.publicKey,
    required this.secretKey,
  });

  /// 32-byte Ed25519 seed.
  final Uint8List seed;

  /// 32-byte public key.
  final Uint8List publicKey;

  /// 64-byte libsodium secret key (seed ‖ public key).
  final Uint8List secretKey;
}

SigningKeyPair signingKeyPairFromSeed(Uint8List seed) {
  requireLength(seed, 32, 'seed');
  return withSecureKey(seed, (s) {
    final kp = sodium.crypto.sign.seedKeyPair(s);
    try {
      return SigningKeyPair(
        seed: Uint8List.fromList(seed),
        publicKey: kp.publicKey,
        secretKey: kp.secretKey.extractBytes(),
      );
    } finally {
      kp.secretKey.dispose();
    }
  });
}

SigningKeyPair generateSigningKeyPair() =>
    signingKeyPairFromSeed(randomBytes(32));

Uint8List signDetached(Uint8List message, Uint8List secretKey) {
  requireLength(secretKey, 64, 'secretKey');
  return withSecureKey(
    secretKey,
    (sk) => sodium.crypto.sign.detached(message: message, secretKey: sk),
  );
}

bool verifyDetached(
  Uint8List signature,
  Uint8List message,
  Uint8List publicKey,
) {
  if (signature.length != 64 || publicKey.length != 32) return false;
  try {
    return sodium.crypto.sign.verifyDetached(
      message: message,
      signature: signature,
      publicKey: publicKey,
    );
  } on Exception {
    return false;
  }
}

// ---------------------------------------------------------------- device enrollment

const List<String> platforms = [
  'ios',
  'android',
  'macos',
  'windows',
  'linux',
  'web',
  'extension',
  'cli',
];

class EnrollmentStatement {
  EnrollmentStatement({
    required this.accountId,
    required this.deviceId,
    required this.devicePublicKey,
    required this.platform,
    required this.createdAtMs,
  });

  final Uint8List accountId;
  final Uint8List deviceId;
  final Uint8List devicePublicKey;

  /// One of [platforms].
  final String platform;

  /// Unix time in milliseconds.
  final int createdAtMs;
}

Uint8List enrollmentStatementBytes(EnrollmentStatement s) {
  requireLength(s.accountId, 16, 'accountId');
  requireLength(s.deviceId, 16, 'deviceId');
  requireLength(s.devicePublicKey, 32, 'devicePublicKey');
  if (!platforms.contains(s.platform)) {
    fail(LisoErrorCode.invalidArgument, 'unknown platform');
  }
  return encodeTuple([
    'liso/v2/device-enrollment',
    s.accountId,
    s.deviceId,
    s.devicePublicKey,
    s.platform,
    u64(s.createdAtMs),
  ]);
}

Uint8List signEnrollment(EnrollmentStatement s, Uint8List identitySecretKey) =>
    signDetached(enrollmentStatementBytes(s), identitySecretKey);

bool verifyEnrollment(
  EnrollmentStatement s,
  Uint8List signature,
  Uint8List identityPublicKey,
) => verifyDetached(signature, enrollmentStatementBytes(s), identityPublicKey);

// ---------------------------------------------------------------- auth challenge

class AuthChallenge {
  AuthChallenge({
    required this.purpose,
    required this.serverOrigin,
    required this.subjectId,
    required this.challenge,
    required this.expiresAtMs,
  });

  /// "device-session" or "recovery-login".
  final String purpose;

  /// Lowercase origin, e.g. "https://sync.example.com" (no trailing slash).
  final String serverOrigin;

  /// device_id for "device-session", account_id for "recovery-login".
  final Uint8List subjectId;

  /// 32 random bytes issued by the server.
  final Uint8List challenge;

  /// Unix time in milliseconds after which the server rejects the response.
  final int expiresAtMs;
}

Uint8List challengeBytes(AuthChallenge c) {
  if (c.purpose != 'device-session' && c.purpose != 'recovery-login') {
    fail(LisoErrorCode.invalidArgument, 'unknown challenge purpose');
  }
  if (!isPrintableAscii(c.serverOrigin, 1, 255)) {
    fail(LisoErrorCode.invalidArgument, 'serverOrigin');
  }
  requireLength(c.subjectId, 16, 'subjectId');
  requireLength(c.challenge, 32, 'challenge');
  return encodeTuple([
    'liso/v2/auth-challenge',
    c.purpose,
    c.serverOrigin,
    c.subjectId,
    c.challenge,
    u64(c.expiresAtMs),
  ]);
}

Uint8List signChallenge(AuthChallenge c, Uint8List secretKey) =>
    signDetached(challengeBytes(c), secretKey);

bool verifyChallenge(
  AuthChallenge c,
  Uint8List signature,
  Uint8List publicKey,
) => verifyDetached(signature, challengeBytes(c), publicKey);
