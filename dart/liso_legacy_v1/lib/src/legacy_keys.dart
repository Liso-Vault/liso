import 'dart:convert';
import 'dart:typed_data';

import 'crypto/bytes.dart';
import 'crypto/legacy_bip32.dart';
import 'crypto/legacy_bip39.dart';
import 'crypto/legacy_eth.dart';
import 'crypto/legacy_keystore.dart';
import 'crypto/secp256k1.dart';
import 'errors.dart';

/// Derivation path of the v1 wallet (`WalletService.mnemonicToPrivateKeyHex`,
/// index 0).
const legacyDerivationPath = "m/44'/60'/0'/0/0";

/// Message whose personal_sign signature yields the cipher key.
const legacyCipherKeyMessage = 'liso';

/// Message whose personal_sign signature yields the Supabase password.
const legacyAuthMessage = 'auth';

/// The v1 wallet: private key, address and everything derived from them.
///
/// Holds secret material. Call [dispose] when done; [toString] is redacted.
class LegacyV1Keys {
  LegacyV1Keys._(this._privateKey);

  /// From a v1 recovery phrase. The input is trimmed like v1's restore screen;
  /// nothing else is normalized (no NFKD, see [legacyMnemonicToSeed]).
  factory LegacyV1Keys.fromMnemonic(String mnemonic) {
    final seed = legacyMnemonicToSeed(legacyNormalizeMnemonicInput(mnemonic));
    final node = LegacyBip32Node.fromSeed(seed).derivePath(legacyDerivationPath);
    wipe(seed);
    return LegacyV1Keys._(Uint8List.fromList(node.privateKey));
  }

  /// From a 64-hex private key (`wallet-private-key-hex`).
  factory LegacyV1Keys.fromPrivateKeyHex(String hex) {
    final Uint8List key;
    try {
      key = hexToBytes(hex.trim());
    } on FormatException {
      throw const LegacyFormatException('Private key is not hex');
    }
    return LegacyV1Keys.fromPrivateKey(key);
  }

  factory LegacyV1Keys.fromPrivateKey(Uint8List privateKey) {
    if (!isValidPrivateScalar(privateKey)) {
      throw const LegacyFormatException('Invalid secp256k1 private key');
    }
    return LegacyV1Keys._(Uint8List.fromList(privateKey));
  }

  /// From a Keystore V3 JSON and its password (scrypt: slow).
  factory LegacyV1Keys.fromKeystore(String keystoreJson, String password) =>
      LegacyV1Keys._(decryptKeystoreV3(keystoreJson, password));

  final Uint8List _privateKey;
  String? _address;
  Uint8List? _cipherKey;

  /// Copy of the 32-byte private key.
  Uint8List get privateKey => Uint8List.fromList(_privateKey);

  String get privateKeyHex => bytesToHex(_privateKey);

  /// EIP-55 checksummed address (`0x…`), as v1 `eip55With0x`.
  String get address => _address ??= toEip55(addressFromPrivateKey(_privateKey));

  /// personal_sign("liso") as v1 stored it in `wallet-signature`.
  String get cipherKeySignature =>
      legacyPersonalSign(_privateKey, utf8.encode(legacyCipherKeyMessage));

  /// The v1 vault key: ASCII bytes of the first 32 characters of
  /// [cipherKeySignature] (`"0x"` + 30 hex chars of r; 120 bits of entropy).
  Uint8List get cipherKey =>
      Uint8List.fromList(_cipherKey ??= cipherKeyFromSignature(cipherKeySignature));

  /// Legacy Supabase account email: `<EIP55>-0@liso.dev`.
  String get supabaseEmail => '$address-0@liso.dev';

  /// Legacy Supabase password: first 20 chars of personal_sign("auth").
  String get supabasePassword =>
      legacyPersonalSign(_privateKey, utf8.encode(legacyAuthMessage))
          .substring(0, 20);

  /// EIP-191 personal_sign of an arbitrary UTF-8 [message] (legacy bridge
  /// challenge). Returns the `0x` ‖ r ‖ s ‖ v hex string.
  String signPersonalMessage(String message) =>
      legacyPersonalSign(_privateKey, utf8.encode(message));

  /// EIP-191 personal_sign of raw bytes.
  String signPersonalBytes(List<int> message) =>
      legacyPersonalSign(_privateKey, message);

  /// Overwrites cached key material.
  void dispose() {
    wipe(_privateKey);
    wipe(_cipherKey);
  }

  @override
  String toString() => 'LegacyV1Keys(<redacted>)';

  /// cipherKey from a stored `wallet-signature` string.
  static Uint8List cipherKeyFromSignature(String signature) {
    final bytes = utf8.encode(signature);
    if (bytes.length < 32) {
      throw const LegacyFormatException('Signature too short for a cipher key');
    }
    return Uint8List.fromList(bytes.sublist(0, 32));
  }

  /// Lowercase address recovered from a personal_sign [signature] over
  /// [message], or null. For verifying bridge challenges in tests and tools.
  static String? recoverAddress(String signature, String message) =>
      recoverPersonalSignAddress(signature, utf8.encode(message));
}
