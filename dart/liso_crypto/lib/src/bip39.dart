import 'dart:typed_data';

import 'bip39_wordlist.dart';
import 'encoding.dart';
import 'errors.dart';
import 'hash.dart';
import 'sodium_loader.dart';

final Map<String, int> _wordIndex = {
  for (var i = 0; i < bip39EnglishWordlist.length; i++)
    bip39EnglishWordlist[i]: i,
};
const _validWordCounts = {12, 15, 18, 21, 24};
final _whitespace = RegExp(r'[ \t\r\n]+');

/// SPEC §1.2: split on ASCII whitespace, lowercase ASCII, join with one space.
String normalizeMnemonic(String input) {
  if (!isAscii(input)) {
    fail(LisoErrorCode.invalidMnemonic, 'non-ASCII characters');
  }
  return input
      .toLowerCase()
      .split(_whitespace)
      .where((w) => w.isNotEmpty)
      .join(' ');
}

/// Entropy (16, 20, 24, 28 or 32 bytes) to an English mnemonic.
String entropyToMnemonic(Uint8List entropy) {
  if (entropy.length < 16 || entropy.length > 32 || entropy.length % 4 != 0) {
    fail(
      LisoErrorCode.invalidArgument,
      'entropy must be 16..32 bytes in steps of 4',
    );
  }
  final checksumBits = entropy.length ~/ 4;
  final hash = sha256(entropy);
  final bits = StringBuffer();
  for (final b in entropy) {
    bits.write(b.toRadixString(2).padLeft(8, '0'));
  }
  bits.write(
    hash[0].toRadixString(2).padLeft(8, '0').substring(0, checksumBits),
  );
  final s = bits.toString();
  final words = <String>[];
  for (var i = 0; i < s.length; i += 11) {
    words.add(
      bip39EnglishWordlist[int.parse(s.substring(i, i + 11), radix: 2)],
    );
  }
  return words.join(' ');
}

/// Mnemonic to entropy. Throws `invalid_mnemonic` (word count / unknown word) or `invalid_checksum`.
Uint8List mnemonicToEntropy(String mnemonic) {
  final normalized = normalizeMnemonic(mnemonic);
  final words = normalized.isEmpty ? <String>[] : normalized.split(' ');
  if (!_validWordCounts.contains(words.length)) {
    fail(LisoErrorCode.invalidMnemonic, 'bad word count');
  }
  final bits = StringBuffer();
  for (final w in words) {
    final idx =
        _wordIndex[w] ?? fail(LisoErrorCode.invalidMnemonic, 'unknown word');
    bits.write(idx.toRadixString(2).padLeft(11, '0'));
  }
  final s = bits.toString();
  final checksumBits = s.length ~/ 33;
  final entropyBits = s.length - checksumBits;
  final entropy = Uint8List(entropyBits ~/ 8);
  for (var i = 0; i < entropy.length; i++) {
    entropy[i] = int.parse(s.substring(i * 8, i * 8 + 8), radix: 2);
  }
  final expected = sha256(
    entropy,
  )[0].toRadixString(2).padLeft(8, '0').substring(0, checksumBits);
  if (expected != s.substring(entropyBits)) fail(LisoErrorCode.invalidChecksum);
  return entropy;
}

bool validateMnemonic(String mnemonic) {
  try {
    mnemonicToEntropy(mnemonic);
    return true;
  } on LisoCryptoException {
    return false;
  }
}

/// New random recovery phrase: 12 words (default, 128-bit) or 24 words (256-bit).
String generateMnemonic({int words = 12}) {
  if (words != 12 && words != 24) {
    fail(LisoErrorCode.invalidArgument, 'words must be 12 or 24');
  }
  final entropy = randomBytes(words == 12 ? 16 : 32);
  try {
    return entropyToMnemonic(entropy);
  } finally {
    wipe(entropy);
  }
}

/// BIP-39 seed (64 bytes). Validates the checksum first. Liso always uses an
/// empty passphrase; only ASCII passphrases are supported (no NFKD needed).
Uint8List mnemonicToSeed(String mnemonic, {String passphrase = ''}) {
  mnemonicToEntropy(mnemonic);
  if (!isAscii(passphrase)) {
    fail(LisoErrorCode.invalidArgument, 'passphrase must be ASCII');
  }
  return pbkdf2HmacSha512(
    utf8Bytes(normalizeMnemonic(mnemonic)),
    utf8Bytes('mnemonic$passphrase'),
    2048,
    64,
  );
}
