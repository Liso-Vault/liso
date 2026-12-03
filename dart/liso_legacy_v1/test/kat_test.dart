import 'dart:convert';
import 'dart:io';

import 'package:liso_legacy_v1/liso_legacy_v1.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  group('wallet KATs (generated with bip39 1.0.6 / bip32 2.0.0 / eth_sig_util 0.0.9)',
      () {
    for (final (i, v) in walletVectors.indexed) {
      group('wallet[$i]', () {
        late LegacyV1Keys keys;
        setUpAll(() => keys = LegacyV1Keys.fromMnemonic(v['mnemonic'] as String));

        test('BIP-39 seed (no NFKD, codeUnits)', () {
          expect(toHex(legacyMnemonicToSeed(v['mnemonic'] as String)),
              v['seed_hex']);
        });

        test("BIP-32 m/44'/60'/0'/0/0 private key", () {
          expect(keys.privateKeyHex, v['private_key_hex']);
        });

        test('EIP-55 address', () {
          expect(keys.address, v['address_eip55']);
        });

        test('personal_sign("liso") signature string', () {
          expect(keys.cipherKeySignature, v['liso_signature']);
        });

        test('cipherKey bytes', () {
          expect(toHex(keys.cipherKey), v['cipher_key_hex']);
          expect(ascii.decode(keys.cipherKey), v['cipher_key_ascii']);
          expect(keys.cipherKey, hasLength(32));
          expect(
              toHex(LegacyV1Keys.cipherKeyFromSignature(v['liso_signature'] as String)),
              v['cipher_key_hex']);
        });

        test('legacy Supabase credentials (personal_sign("auth"))', () {
          expect(keys.supabaseEmail, v['supabase_email']);
          expect(keys.supabasePassword, v['supabase_password']);
          expect(keys.signPersonalMessage('auth'), v['auth_signature']);
        });

        test('EIP-191 signature of a bridge challenge, and recovery', () {
          final sig = keys.signPersonalMessage(v['challenge'] as String);
          expect(sig, v['challenge_signature']);
          expect(LegacyV1Keys.recoverAddress(sig, v['challenge'] as String),
              v['challenge_recovered_address']);
          expect(LegacyV1Keys.recoverAddress(sig, 'tampered'),
              isNot(v['challenge_recovered_address']));
        });

        test('same keys from private key hex', () {
          final k2 = LegacyV1Keys.fromPrivateKeyHex(v['private_key_hex'] as String);
          expect(k2.address, v['address_eip55']);
          expect(toHex(k2.cipherKey), v['cipher_key_hex']);
        });
      });
    }

    test('mnemonic input is trimmed like the v1 restore screen', () {
      final k = LegacyV1Keys.fromMnemonic('  ${w0['mnemonic']}\n');
      expect(k.address, address0);
    });

    test('toString never leaks key material', () {
      final k = LegacyV1Keys.fromMnemonic(w0['mnemonic'] as String);
      expect(k.toString(), isNot(contains(w0['private_key_hex'] as String)));
      expect(k.toString(), contains('redacted'));
    });

    test('dispose wipes the private key', () {
      final k = LegacyV1Keys.fromMnemonic(w0['mnemonic'] as String);
      k.dispose();
      expect(k.privateKey.every((b) => b == 0), isTrue);
    });
  });

  group('AES-256-SIC + PKCS7, zero IV (encrypt 5.0.1)', () {
    final aes = (vectors['aes_sic_pkcs7'] as List).cast<Map<String, dynamic>>();
    for (final (i, v) in aes.indexed) {
      test('vector[$i] encrypt and decrypt byte-for-byte', () {
        final key = hex(v['key_hex'] as String);
        final pt = hex(v['plaintext_hex'] as String);
        final ct = hex(v['ciphertext_hex'] as String);
        expect(toHex(LegacyAes.encrypt(pt, key)), v['ciphertext_hex']);
        expect(LegacyAes.decrypt(ct, key), pt);
      });
    }

    test('empty input cannot be encrypted (as in v1)', () {
      expect(() => LegacyAes.encrypt(const [], cipherKey0), throwsArgumentError);
    });

    test('bad lengths are rejected', () {
      expect(() => LegacyAes.decrypt(hex('00'), cipherKey0),
          throwsA(isA<LegacyDecryptException>()));
    });
  });

  test('Cipher Tool text (base64) KAT', () {
    final v = vectors['cipher_tool_text'] as Map<String, dynamic>;
    final key = hex(v['key_hex'] as String);
    expect(base64Encode(LegacyAes.encrypt(utf8.encode(v['plaintext'] as String), key)),
        v['base64']);
    expect(const LegacyImporter().decryptCipherToolText(v['base64'] as String, key),
        v['plaintext']);
    expect(fixture('cipher_tool.txt').readAsStringSync(), v['base64']);
  });

  test('packages/crypto-spec/vectors/legacy-v1.json matches the fixtures', () {
    final spec = File.fromUri(
        fixturesDir.uri.resolve('../../../../packages/crypto-spec/vectors/legacy-v1.json'));
    if (!spec.existsSync()) {
      markTestSkipped('crypto-spec not present (package exported alone)');
      return;
    }
    final j = jsonDecode(spec.readAsStringSync()) as Map<String, dynamic>;
    for (final k in ['wallets', 'aes_sic_pkcs7', 'cipher_tool_text', 'keystore_v3', 'hive', 'fixtures']) {
      expect(j[k], vectors[k], reason: k);
    }
  });

  group('Keystore V3 (web3dart 3.0.2)', () {
    final v = vectors['keystore_v3'] as Map<String, dynamic>;

    test('fixture file decrypts to the private key', () {
      final json = fixture(v['file'] as String).readAsStringSync();
      final pk = decryptKeystoreV3(json, v['password'] as String);
      expect(toHex(pk), v['private_key_hex']);
      final keys = LegacyV1Keys.fromKeystore(json, v['password'] as String);
      expect(keys.address, v['address_eip55']);
      expect(toHex(keys.cipherKey), w0['cipher_key_hex']);
    });

    test('keystore has v1 parameters and no address field', () {
      final j = v['json'] as Map<String, dynamic>;
      final c = j['crypto'] as Map<String, dynamic>;
      expect(j.containsKey('address'), isFalse);
      expect(c['kdf'], 'scrypt');
      expect(c['cipher'], 'aes-128-ctr');
      expect((c['kdfparams'] as Map)['n'], 8192);
    });

    test('wrong password fails the MAC', () {
      final json = fixture(v['file'] as String).readAsStringSync();
      expect(() => decryptKeystoreV3(json, 'wrong-password'),
          throwsA(isA<LegacyKeystoreException>()));
    });
  });
}
