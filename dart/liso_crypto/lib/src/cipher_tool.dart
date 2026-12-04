import 'dart:typed_data';

import 'aead.dart';
import 'argon2.dart';
import 'chunked.dart';
import 'derive.dart';
import 'encoding.dart';
import 'errors.dart';
import 'export.dart';
import 'file.dart';

const cipherTextPrefix = 'LISO2T:';
final Uint8List cipherFileMagic = utf8Bytes('LISO2C');
const cipherVersion = 0x01;
const cipherModeAmk = 0x01;
const cipherModePassphrase = 0x02;
const cipherTextMaxPlaintext = 1048576;

/// Key source when encrypting with the Cipher Tool.
sealed class CipherToolKey {
  const CipherToolKey();
}

/// Mode 0x01: key = HKDF(AMK, "liso/v2/cipher-tool").
class CipherToolAmkKey extends CipherToolKey {
  const CipherToolAmkKey(this.amk);

  final Uint8List amk;
}

/// Mode 0x02: key = Argon2id(passphrase, params) for non-Liso recipients.
class CipherToolPassphraseKey extends CipherToolKey {
  const CipherToolPassphraseKey(this.passphrase, this.params);

  /// String (UTF-8) or Uint8List.
  final Object passphrase;
  final KdfParams params;
}

class CipherToolDecryptedFile {
  CipherToolDecryptedFile({required this.fileId, required this.plaintext});

  final Uint8List fileId;
  final Uint8List plaintext;
}

Uint8List _keyPrefix(CipherToolKey key) => switch (key) {
  CipherToolAmkKey() => Uint8List.fromList([cipherModeAmk]),
  CipherToolPassphraseKey(:final params) => concatBytes([
    Uint8List.fromList([cipherModePassphrase]),
    encodeKdfParams(params),
  ]),
};

Uint8List _deriveKey(CipherToolKey key) => switch (key) {
  CipherToolAmkKey(:final amk) => deriveCipherToolKey(amk),
  CipherToolPassphraseKey(:final passphrase, :final params) =>
    deriveArgon2idKey(passphrase, params),
};

/// Parses mode ‖ [KdfParams] at [offset]; returns (key, bytes consumed).
(Uint8List, int) _readKeyPrefix(
  Uint8List data,
  int offset,
  Uint8List? amk,
  Object? passphrase,
) {
  if (data.length <= offset) fail(LisoErrorCode.malformed, 'missing mode');
  final mode = data[offset];
  if (mode == cipherModeAmk) {
    if (amk == null) {
      fail(
        LisoErrorCode.invalidArgument,
        'this ciphertext needs the account key (amk)',
      );
    }
    return (deriveCipherToolKey(amk), 1);
  }
  if (mode == cipherModePassphrase) {
    if (data.length < offset + 1 + kdfParamsLength) {
      fail(LisoErrorCode.malformed, 'missing KDF params');
    }
    final params = decodeKdfParams(
      Uint8List.sublistView(data, offset + 1, offset + 1 + kdfParamsLength),
    );
    assertClientKdfParams(params);
    if (passphrase == null) {
      fail(LisoErrorCode.invalidArgument, 'this ciphertext needs a passphrase');
    }
    return (deriveArgon2idKey(passphrase, params), 1 + kdfParamsLength);
  }
  fail(LisoErrorCode.unsupported, 'cipher tool mode');
}

/// SPEC §12.2: "LISO2T:" ‖ base64url(v ‖ mode ‖ [KdfParams] ‖ nonce ‖ ct ‖ tag).
String cipherToolEncryptText({
  required CipherToolKey key,
  required String text,
  Uint8List? nonce,
  bool allowWeakForTesting = false,
}) {
  if (key is CipherToolPassphraseKey && !allowWeakForTesting) {
    assertWriterKdfParams(key.params);
  }
  final pt = utf8Bytes(text);
  if (pt.length > cipherTextMaxPlaintext) {
    fail(LisoErrorCode.tooLarge, 'text too large');
  }
  final prefix = concatBytes([
    Uint8List.fromList([cipherVersion]),
    _keyPrefix(key),
  ]);
  final k = _deriveKey(key);
  final n = nonce ?? newNonce();
  try {
    final ct = aeadEncrypt(
      k,
      n,
      pt,
      encodeTuple(['liso/v2/cipher-tool/text', prefix]),
    );
    return cipherTextPrefix + toBase64Url(concatBytes([prefix, n, ct]));
  } finally {
    k.fillRange(0, k.length, 0);
  }
}

/// Decrypts LISO2T text. Pass [amk] and/or [passphrase]; the header decides which is used.
String cipherToolDecryptText({
  required String armored,
  Uint8List? amk,
  Object? passphrase,
}) {
  final a = armored.trim();
  if (!a.startsWith(cipherTextPrefix)) {
    fail(LisoErrorCode.malformed, 'missing LISO2T: prefix');
  }
  final body = fromBase64Url(a.substring(cipherTextPrefix.length));
  if (body.isEmpty) fail(LisoErrorCode.malformed, 'empty body');
  if (body[0] != cipherVersion) {
    fail(LisoErrorCode.unsupported, 'cipher tool version');
  }
  final (key, length) = _readKeyPrefix(body, 1, amk, passphrase);
  try {
    final p = 1 + length;
    if (body.length < p + 24 + 16) {
      fail(LisoErrorCode.malformed, 'text ciphertext too short');
    }
    final aad = encodeTuple([
      'liso/v2/cipher-tool/text',
      Uint8List.sublistView(body, 0, p),
    ]);
    return fromUtf8(
      aeadDecrypt(
        key,
        Uint8List.sublistView(body, p, p + 24),
        Uint8List.sublistView(body, p + 24),
        aad,
      ),
    );
  } finally {
    key.fillRange(0, key.length, 0);
  }
}

/// SPEC §12.3: "LISO2C" ‖ 0x00 ‖ 0x01 ‖ mode ‖ [KdfParams] ‖ LISO2F stream keyed by the cipher key.
Uint8List cipherToolEncryptFile({
  required CipherToolKey key,
  required Uint8List fileId,
  required Uint8List plaintext,
  int chunkSize = defaultChunkSize,
  List<Uint8List>? nonces,
  bool allowWeakForTesting = false,
}) {
  if (key is CipherToolPassphraseKey && !allowWeakForTesting) {
    assertWriterKdfParams(key.params);
  }
  final k = _deriveKey(key);
  try {
    return concatBytes([
      cipherFileMagic,
      Uint8List.fromList([0x00, cipherVersion]),
      _keyPrefix(key),
      encryptFile(
        dek: k,
        fileId: fileId,
        plaintext: plaintext,
        chunkSize: chunkSize,
        nonces: nonces,
      ),
    ]);
  } finally {
    k.fillRange(0, k.length, 0);
  }
}

CipherToolDecryptedFile cipherToolDecryptFile({
  required Uint8List data,
  Uint8List? amk,
  Object? passphrase,
}) {
  if (data.length < 9 ||
      !bytesEqual(Uint8List.sublistView(data, 0, 6), cipherFileMagic) ||
      data[6] != 0x00) {
    fail(LisoErrorCode.malformed, 'bad magic');
  }
  if (data[7] != cipherVersion) {
    fail(LisoErrorCode.unsupported, 'cipher tool version');
  }
  final (key, length) = _readKeyPrefix(data, 8, amk, passphrase);
  try {
    final r = decryptFile(
      dek: key,
      data: Uint8List.sublistView(data, 8 + length),
    );
    return CipherToolDecryptedFile(fileId: r.fileId, plaintext: r.plaintext);
  } finally {
    key.fillRange(0, key.length, 0);
  }
}

enum DetectedFormat { liso2t, liso2c, liso2f, liso2e, unknown }

/// Identifies v2 outputs from text. [DetectedFormat.unknown] may be headerless
/// v1 Cipher Tool output (see liso_legacy_v1).
DetectedFormat detectFormatText(String input) =>
    input.trim().startsWith(cipherTextPrefix)
    ? DetectedFormat.liso2t
    : DetectedFormat.unknown;

/// Identifies v2 outputs from bytes.
DetectedFormat detectFormatBytes(Uint8List input) {
  if (input.length < 7) return DetectedFormat.unknown;
  bool isMagic(Uint8List magic) =>
      bytesEqual(Uint8List.sublistView(input, 0, 6), magic) && input[6] == 0x00;
  if (isMagic(cipherFileMagic)) return DetectedFormat.liso2c;
  if (isMagic(fileMagic)) return DetectedFormat.liso2f;
  if (isMagic(exportMagic)) return DetectedFormat.liso2e;
  if (String.fromCharCodes(input.sublist(0, 7)) == cipherTextPrefix) {
    return DetectedFormat.liso2t;
  }
  return DetectedFormat.unknown;
}
