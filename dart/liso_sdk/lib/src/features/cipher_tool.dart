// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_legacy_v1/liso_legacy_v1.dart';

import '../core/crypto_jobs.dart';
import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';

/// Result of [CipherToolService.decryptText] / [CipherToolService.decryptFile].
class CipherToolResult<T> {
  const CipherToolResult(this.value, {required this.wasV1});
  final T value;

  /// True when the input was headerless Liso 1.x output decrypted with the v1 key.
  final bool wasV1;
}

/// Cipher Tool v2 (SPEC §12): `LISO2T` text and `LISO2C` files keyed by the account (AMK
/// subkey) or by a passphrase for people without Liso. Falls back to Liso 1.x Cipher Tool output
/// when a v1 recovery phrase is given.
class CipherToolService {
  CipherToolService(this.liso);

  final Liso liso;

  bool get _isolate => liso.config.kdfInIsolate;

  cr.CipherToolKey _key(String? passphrase) => passphrase == null
      ? cr.CipherToolAmkKey(liso.keys.amk)
      : cr.CipherToolPassphraseKey(passphrase, liso.config.kdf.newParams());

  /// The AMK for account-keyed ciphertext (only without a passphrase and while unlocked).
  Uint8List? _amkFor(String? passphrase) =>
      passphrase == null && liso.isUnlocked ? liso.keys.amk : null;

  /// Encrypts [text]; with [passphrase] anyone with it can decrypt, otherwise only this account.
  /// A passphrase means Argon2id on the calling isolate: prefer [encryptTextAsync].
  String encryptText(String text, {String? passphrase}) =>
      cr.cipherToolEncryptText(
        key: _key(passphrase),
        text: text,
        allowWeakForTesting: liso.config.kdf.allowWeakForTesting,
      );

  /// [encryptText] with the passphrase derivation on a worker isolate.
  Future<String> encryptTextAsync(String text, {String? passphrase}) async {
    if (passphrase == null) return encryptText(text);
    return runCryptoJob(
      _encryptTextJob(
        text,
        passphrase,
        liso.config.kdf.newParams(),
        liso.config.kdf.allowWeakForTesting,
      ),
      isolate: _isolate,
    );
  }

  /// A passphrase means Argon2id on the calling isolate: prefer [encryptFileAsync].
  Uint8List encryptFile(Uint8List bytes, {String? passphrase}) =>
      cr.cipherToolEncryptFile(
        key: _key(passphrase),
        fileId: uuidBytes(newUuidV7(clock: liso.clock)),
        plaintext: bytes,
        allowWeakForTesting: liso.config.kdf.allowWeakForTesting,
      );

  /// [encryptFile] with the passphrase derivation and encryption on a worker isolate.
  Future<Uint8List> encryptFileAsync(
    Uint8List bytes, {
    String? passphrase,
  }) async {
    if (passphrase == null || !_isolate) {
      return encryptFile(bytes, passphrase: passphrase);
    }
    return runCryptoJob(
      _encryptFileJob(
        bytes,
        passphrase,
        liso.config.kdf.newParams(),
        uuidBytes(newUuidV7(clock: liso.clock)),
        liso.config.kdf.allowWeakForTesting,
      ),
      isolate: _isolate,
    );
  }

  static bool isV2Text(String input) =>
      cr.detectFormatText(input) == cr.DetectedFormat.liso2t;

  static cr.DetectedFormat detect(Uint8List bytes) =>
      cr.detectFormatBytes(bytes);

  /// A passphrase (Argon2id) or a v1 phrase (BIP-39 PBKDF2) blocks the calling isolate: prefer
  /// [decryptTextAsync].
  CipherToolResult<String> decryptText(
    String input, {
    String? passphrase,
    String? v1Mnemonic,
  }) => _decryptText(input, _amkFor(passphrase), passphrase, v1Mnemonic);

  /// [decryptText] with the passphrase or v1 key derivation on a worker isolate.
  Future<CipherToolResult<String>> decryptTextAsync(
    String input, {
    String? passphrase,
    String? v1Mnemonic,
  }) async {
    // Account-keyed v2 text needs only HKDF: decrypt here so the AMK never leaves this isolate.
    if (passphrase == null && isV2Text(input)) {
      return decryptText(input, v1Mnemonic: v1Mnemonic);
    }
    return runCryptoJob(
      _decryptTextJob(input, passphrase, v1Mnemonic),
      isolate: _isolate,
    );
  }

  /// A passphrase (Argon2id) or a v1 phrase (BIP-39 PBKDF2) blocks the calling isolate: prefer
  /// [decryptFileAsync].
  CipherToolResult<Uint8List> decryptFile(
    Uint8List data, {
    String? passphrase,
    String? v1Mnemonic,
  }) => _decryptFile(data, _amkFor(passphrase), passphrase, v1Mnemonic);

  /// [decryptFile] with the passphrase or v1 key derivation and decryption on a worker isolate.
  Future<CipherToolResult<Uint8List>> decryptFileAsync(
    Uint8List data, {
    String? passphrase,
    String? v1Mnemonic,
  }) async {
    if (passphrase == null &&
        cr.detectFormatBytes(data) == cr.DetectedFormat.liso2c) {
      return decryptFile(data, v1Mnemonic: v1Mnemonic);
    }
    if (!_isolate) return _decryptFile(data, null, passphrase, v1Mnemonic);
    final (bytes, wasV1) = await runCryptoJob(
      _decryptFileJob(data, passphrase, v1Mnemonic),
      isolate: true,
    );
    return CipherToolResult(unpackSecret(bytes), wasV1: wasV1);
  }

  // ---------------------------------------------------------------- worker jobs

  static String Function() _encryptTextJob(
    String text,
    String passphrase,
    cr.KdfParams params,
    bool allowWeakForTesting,
  ) =>
      () => cr.cipherToolEncryptText(
        key: cr.CipherToolPassphraseKey(passphrase, params),
        text: text,
        allowWeakForTesting: allowWeakForTesting,
      );

  static Uint8List Function() _encryptFileJob(
    Uint8List bytes,
    String passphrase,
    cr.KdfParams params,
    Uint8List fileId,
    bool allowWeakForTesting,
  ) => () {
    try {
      return cr.cipherToolEncryptFile(
        key: cr.CipherToolPassphraseKey(passphrase, params),
        fileId: fileId,
        plaintext: bytes,
        allowWeakForTesting: allowWeakForTesting,
      );
    } finally {
      cr.wipe(bytes); // only ever called on the worker's copy
    }
  };

  static CipherToolResult<String> Function() _decryptTextJob(
    String input,
    String? passphrase,
    String? v1Mnemonic,
  ) =>
      () => _decryptText(input, null, passphrase, v1Mnemonic);

  static (SecretTransfer, bool) Function() _decryptFileJob(
    Uint8List data,
    String? passphrase,
    String? v1Mnemonic,
  ) => () {
    final r = _decryptFile(data, null, passphrase, v1Mnemonic);
    return (sendSecret(r.value), r.wasV1);
  };

  // ---------------------------------------------------------------- shared logic

  static CipherToolResult<String> _decryptText(
    String input,
    Uint8List? amk,
    String? passphrase,
    String? v1Mnemonic,
  ) {
    if (isV2Text(input)) {
      try {
        return CipherToolResult(
          cr.cipherToolDecryptText(
            armored: input,
            amk: amk,
            passphrase: passphrase,
          ),
          wasV1: false,
        );
      } on cr.LisoCryptoException catch (e) {
        throw LisoAuthException('cannot decrypt (${e.code.wire})');
      }
    }
    if (v1Mnemonic == null) {
      throw const LisoUnsupportedException(
        'not Liso 2 Cipher Tool text; give the Liso 1.x recovery phrase to try v1',
      );
    }
    final keys = LegacyV1Keys.fromMnemonic(v1Mnemonic);
    try {
      return CipherToolResult(
        const LegacyImporter().decryptCipherToolText(
          input.trim(),
          keys.cipherKey,
        ),
        wasV1: true,
      );
    } on LegacyException catch (e) {
      throw LisoAuthException('v1 decrypt failed: ${e.message}');
    } finally {
      keys.dispose();
    }
  }

  static CipherToolResult<Uint8List> _decryptFile(
    Uint8List data,
    Uint8List? amk,
    String? passphrase,
    String? v1Mnemonic,
  ) {
    if (cr.detectFormatBytes(data) == cr.DetectedFormat.liso2c) {
      try {
        return CipherToolResult(
          cr
              .cipherToolDecryptFile(
                data: data,
                amk: amk,
                passphrase: passphrase,
              )
              .plaintext,
          wasV1: false,
        );
      } on cr.LisoCryptoException catch (e) {
        throw LisoAuthException('cannot decrypt (${e.code.wire})');
      }
    }
    if (v1Mnemonic == null) {
      throw const LisoUnsupportedException(
        'not a Liso 2 Cipher Tool file; give the Liso 1.x recovery phrase to try v1',
      );
    }
    final keys = LegacyV1Keys.fromMnemonic(v1Mnemonic);
    try {
      return CipherToolResult(
        const LegacyImporter().decryptAttachment(data, keys.cipherKey).bytes,
        wasV1: true,
      );
    } on LegacyException catch (e) {
      throw LisoAuthException('v1 decrypt failed: ${e.message}');
    } finally {
      keys.dispose();
    }
  }
}
