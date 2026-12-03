import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/sic.dart';
import 'package:pointycastle/padded_block_cipher/padded_block_cipher_impl.dart';
import 'package:pointycastle/paddings/pkcs7.dart';
import 'package:pointycastle/stream/sic.dart';

import '../errors.dart';

/// v1 file cipher: `encrypt 5.0.1` `AES(key)` defaults = AES-256 in SIC mode
/// (CTR with a full 128-bit big-endian counter) with PKCS7 padding and a
/// 16-byte zero IV. No header, no MAC.
///
/// Because CTR is a stream mode, the PKCS7 check is the only integrity
/// signal: a wrong key fails it with probability ~255/256. Callers must parse
/// the plaintext (UTF-8 + JSON) before trusting it.
class LegacyAes {
  LegacyAes._();

  static final Uint8List _zeroIv = Uint8List(16);

  static PaddedBlockCipherImpl _cipher(bool forEncryption, Uint8List key) {
    if (key.length != 32) {
      throw ArgumentError('v1 cipher keys are 32 bytes');
    }
    return PaddedBlockCipherImpl(
      PKCS7Padding(),
      SICBlockCipher(16, SICStreamCipher(AESEngine())),
    )..init(
        forEncryption,
        PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
          ParametersWithIV<KeyParameter>(KeyParameter(key), _zeroIv),
          null,
        ),
      );
  }

  /// Encrypts like v1 `CipherService.encrypt`. v1 could not encrypt an empty
  /// input (pointycastle threw), so neither can this.
  static Uint8List encrypt(List<int> plaintext, Uint8List key) {
    if (plaintext.isEmpty) {
      throw ArgumentError('v1 could not encrypt an empty input');
    }
    return _cipher(true, key).process(Uint8List.fromList(plaintext));
  }

  /// Decrypts like v1 `CipherService.decrypt`. Throws
  /// [LegacyDecryptException] on bad length or padding.
  static Uint8List decrypt(Uint8List ciphertext, Uint8List key) {
    if (ciphertext.isEmpty || ciphertext.length % 16 != 0) {
      throw const LegacyDecryptException(
          'Ciphertext length is not a positive multiple of 16');
    }
    try {
      return _cipher(false, key).process(ciphertext);
    } on ArgumentError {
      throw const LegacyDecryptException(
          'Invalid padding: wrong key or not a v1 file');
    }
  }
}
