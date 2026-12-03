import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/digests/sha512.dart';
import 'package:pointycastle/key_derivators/api.dart' show Pbkdf2Parameters;
import 'package:pointycastle/key_derivators/pbkdf2.dart';
import 'package:pointycastle/macs/hmac.dart';

/// BIP-39 mnemonic-to-seed exactly as `bip39 1.0.6` computed it.
///
/// Differences from the BIP-39 spec, kept on purpose:
/// - no NFKD normalization of mnemonic or passphrase;
/// - the mnemonic is turned into bytes with `Uint8List.fromList(codeUnits)`,
///   which keeps only the low 8 bits of each UTF-16 code unit. For the English
///   word list this equals UTF-8.
/// - no word-list or checksum validation (v1 validated in the UI only).
Uint8List legacyMnemonicToSeed(String mnemonic, {String passphrase = ''}) {
  final salt = Uint8List.fromList(utf8.encode('mnemonic$passphrase'));
  final derivator = PBKDF2KeyDerivator(HMac(SHA512Digest(), 128))
    ..init(Pbkdf2Parameters(salt, 2048, 64));
  return derivator.process(Uint8List.fromList(mnemonic.codeUnits));
}

/// v1 trimmed the seed text field before deriving (`seedController.text.trim()`).
/// Inner whitespace was left untouched.
String legacyNormalizeMnemonicInput(String input) => input.trim();
