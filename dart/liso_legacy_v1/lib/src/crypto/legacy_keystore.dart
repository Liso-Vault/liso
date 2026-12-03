import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/pbkdf2.dart';
import 'package:pointycastle/key_derivators/scrypt.dart';
import 'package:pointycastle/macs/hmac.dart';
import 'package:pointycastle/stream/ctr.dart';

import '../errors.dart';
import 'bytes.dart';
import 'secp256k1.dart';

/// Decrypts an Ethereum Keystore V3 JSON (`.wallet.json`, or the `wallet`
/// value in the v1 Persistence box) like web3dart 3.0.2 `Wallet.fromJson`.
///
/// v1 wrote scrypt (N=8192, r=8, p=1, dklen=32), aes-128-ctr, and no
/// `address` field. pbkdf2-hmac-sha256 is also accepted.
///
/// Returns the 32-byte private key. Slow (scrypt): run off the UI isolate.
Uint8List decryptKeystoreV3(String keystoreJson, String password) {
  final Object? decoded;
  try {
    decoded = jsonDecode(keystoreJson);
  } on FormatException {
    throw const LegacyFormatException('Keystore is not JSON');
  }
  if (decoded is! Map<String, dynamic>) {
    throw const LegacyFormatException('Keystore is not a JSON object');
  }
  if (decoded['version'] != 3) {
    throw const LegacyFormatException('Only Keystore V3 is supported');
  }
  final c = decoded['crypto'] ?? decoded['Crypto'];
  if (c is! Map<String, dynamic>) {
    throw const LegacyFormatException('Keystore has no crypto section');
  }
  final kdf = c['kdf'];
  final params = c['kdfparams'];
  if (params is! Map<String, dynamic>) {
    throw const LegacyFormatException('Keystore has no kdfparams');
  }
  final pw = Uint8List.fromList(utf8.encode(password));
  final Uint8List derived;
  try {
    switch (kdf) {
      case 'scrypt':
        derived = (Scrypt()
              ..init(ScryptParameters(
                params['n'] as int,
                params['r'] as int,
                params['p'] as int,
                params['dklen'] as int,
                hexToBytes(params['salt'] as String),
              )))
            .process(pw);
      case 'pbkdf2':
        if (params['prf'] != 'hmac-sha256') {
          throw const LegacyFormatException('Unsupported pbkdf2 prf');
        }
        derived = (PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
              ..init(Pbkdf2Parameters(
                hexToBytes(params['salt'] as String),
                params['c'] as int,
                params['dklen'] as int,
              )))
            .process(pw);
      default:
        throw const LegacyFormatException('Unsupported keystore kdf');
    }
  } on TypeError {
    throw const LegacyFormatException('Malformed kdfparams');
  }
  if (derived.length < 32) {
    throw const LegacyFormatException('Keystore dklen too short');
  }

  final ciphertext = hexToBytes(c['ciphertext'] as String? ?? '');
  final mac = keccak256([...derived.sublist(16, 32), ...ciphertext]);
  final expected = hexToBytes(c['mac'] as String? ?? '');
  if (!constantTimeEquals(mac, expected)) {
    throw const LegacyKeystoreException(
        'Wrong password or corrupted keystore (MAC mismatch)');
  }
  if (c['cipher'] != 'aes-128-ctr') {
    throw const LegacyFormatException('Only aes-128-ctr keystores are supported');
  }
  final cp = c['cipherparams'];
  final iv = hexToBytes(cp is Map ? cp['iv'] as String? ?? '' : '');
  final ctr = CTRStreamCipher(AESEngine())
    ..init(
      false,
      ParametersWithIV<KeyParameter>(
          KeyParameter(Uint8List.fromList(derived.sublist(0, 16))), iv),
    );
  final privateKey = ctr.process(ciphertext);
  wipe(derived);
  if (!isValidPrivateScalar(privateKey)) {
    throw const LegacyFormatException('Keystore private key is invalid');
  }
  return privateKey;
}
