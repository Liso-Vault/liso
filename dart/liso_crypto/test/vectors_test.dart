// Runs every shared vector in packages/crypto-spec/vectors against the Dart implementation.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart';
import 'package:test/test.dart';

typedef J = Map<String, dynamic>;

Directory _findVectorsDir() {
  var dir = Directory.current.absolute;
  while (true) {
    final candidate = Directory('${dir.path}/packages/crypto-spec/vectors');
    if (candidate.existsSync()) return candidate;
    final parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError(
        'packages/crypto-spec/vectors not found above ${Directory.current.path}',
      );
    }
    dir = parent;
  }
}

final Directory _vectorsDir = _findVectorsDir();

J load(String name) =>
    jsonDecode(File('${_vectorsDir.path}/$name').readAsStringSync()) as J;
List<J> list(J v, String key) => (v[key] as List<dynamic>).cast<J>();
Uint8List h(Object? s) => fromHex(s! as String);
String hex(Uint8List b) => toHex(b);
int i64(Object? s) => int.parse(s! as String);
Uint8List pattern(int n) =>
    Uint8List.fromList(List<int>.generate(n, (i) => i % 251));
List<Uint8List> nonces(J c) => (c['nonces'] as List<dynamic>).map(h).toList();

KdfParams params(J c) => KdfParams(
  memKib: c['mem_kib'] as int,
  iterations: c['iterations'] as int,
  parallelism: c['parallelism'] as int,
  salt: h(c['salt']),
);

void expectError(void Function() fn, Object? code) {
  expect(
    fn,
    throwsA(
      isA<LisoCryptoException>().having((e) => e.code.wire, 'code', code),
    ),
  );
}

void main() {
  setUpAll(ready);

  group('encoding.json', () {
    final v = load('encoding.json');
    for (final c in list(v, 'tuple')) {
      test('tuple: ${c['name']}', () {
        final parts = (c['parts'] as List<dynamic>).cast<J>().map<Object>((p) {
          if (p.containsKey('str')) return p['str'] as String;
          if (p.containsKey('hex')) return h(p['hex']);
          if (p.containsKey('u8')) return u8(p['u8'] as int);
          if (p.containsKey('u32')) return u32(p['u32'] as int);
          return u64Big(BigInt.parse(p['u64'] as String));
        }).toList();
        expect(hex(encodeTuple(parts)), c['expected']);
      });
    }
    for (final c in list(v, 'base64url')) {
      test('base64url ${c['hex']}', () {
        expect(toBase64Url(h(c['hex'])), c['base64url']);
        expect(hex(fromBase64Url(c['base64url'] as String)), c['hex']);
      });
    }
    for (final c in list(v, 'base64url_invalid')) {
      test(
        'base64url invalid: ${c['name']}',
        () => expectError(
          () => fromBase64Url(c['base64url'] as String),
          c['error'],
        ),
      );
    }
    for (final c in list(v, 'base32')) {
      test(
        'base32 ${c['hex']}',
        () => expect(toBase32(h(c['hex'])), c['base32']),
      );
    }
    for (final c in list(v, 'uuid')) {
      test('uuid ${c['uuid']}', () {
        expect(hex(uuidToBytes(c['uuid'] as String)), c['hex']);
        expect(uuidFromBytes(h(c['hex'])), c['uuid']);
      });
    }
  });

  group('bip39.json', () {
    final v = load('bip39.json');
    test('wordlist hash', () {
      expect(bip39EnglishWordlist, hasLength(2048));
      expect(
        hex(sha256(utf8Bytes('${bip39EnglishWordlist.join('\n')}\n'))),
        v['wordlist_sha256'],
      );
    });
    for (final c in [...list(v, 'official'), ...list(v, 'liso')]) {
      test(c['mnemonic'] as String, () {
        final pass = (c['passphrase'] ?? v['official_passphrase']) as String;
        final m = c['mnemonic'] as String;
        expect(entropyToMnemonic(h(c['entropy'])), m);
        expect(hex(mnemonicToEntropy(m)), c['entropy']);
        expect(validateMnemonic(m), isTrue);
        expect(hex(mnemonicToSeed(m, passphrase: pass)), c['seed']);
      });
    }
    for (final c in list(v, 'normalize')) {
      test(
        'normalize',
        () => expect(normalizeMnemonic(c['input'] as String), c['normalized']),
      );
    }
    for (final c in list(v, 'invalid')) {
      test('invalid: ${c['name']}', () {
        expectError(
          () => mnemonicToEntropy(c['mnemonic'] as String),
          c['error'],
        );
        expect(validateMnemonic(c['mnemonic'] as String), isFalse);
      });
    }
    test('generates valid 12 and 24 word phrases', () {
      expect(generateMnemonic().split(' '), hasLength(12));
      final m24 = generateMnemonic(words: 24);
      expect(m24.split(' '), hasLength(24));
      expect(validateMnemonic(m24), isTrue);
    });
  });

  group('derive.json', () {
    final v = load('derive.json');
    for (final c in list(v, 'hkdf')) {
      test(c['name'] as String, () {
        expect(
          hex(
            hkdfSha256(
              h(c['ikm']),
              h(c['info']),
              length: c['length'] as int,
              salt: h(c['salt']),
            ),
          ),
          c['okm'],
        );
      });
    }
    for (final c in list(v, 'seed')) {
      test('seed derivations', () {
        final seed = mnemonicToSeed(c['mnemonic'] as String);
        expect(hex(seed), c['seed']);
        expect(hex(deriveRecoveryKek(seed)), c['recovery_kek']);
        final kp = deriveRecoveryAuthKeyPair(seed);
        expect(hex(kp.seed), c['recovery_auth_seed']);
        expect(hex(kp.publicKey), c['recovery_auth_public_key']);
        expect(hex(derivePqRecoveryAuthSeed(seed)), c['pq_recovery_auth_seed']);
        final pqKp = derivePqRecoveryAuthKeyPair(seed);
        expect(hex(pqKp.seed), c['pq_recovery_auth_seed']);
        expect(hex(pqKp.publicKey), c['pq_recovery_auth_public_key']);
      });
    }
    for (final c in list(v, 'vault_key')) {
      test('vault key derivations', () {
        expect(hex(deriveRecordKey(h(c['vault_key']))), c['record_key']);
        expect(hex(deriveFileWrapKey(h(c['vault_key']))), c['file_wrap_key']);
      });
    }
    for (final c in list(v, 'amk')) {
      test(
        'cipher tool key',
        () =>
            expect(hex(deriveCipherToolKey(h(c['amk']))), c['cipher_tool_key']),
      );
    }
  });

  group('argon2id.json', () {
    final v = load('argon2id.json');
    for (final c in list(v, 'cases')) {
      test(c['name'] as String, () {
        final p = params(c);
        expect(hex(encodeKdfParams(p)), c['encoded_params']);
        expect(decodeKdfParams(h(c['encoded_params'])), p);
        expect(hex(deriveArgon2idKey(c['password'] as String, p)), c['key']);
      });
    }
    for (final c in list(v, 'invalid')) {
      test(
        'invalid: ${c['name']}',
        () => expectError(
          () => decodeKdfParams(h(c['encoded_params'])),
          c['error'],
        ),
      );
    }
  });

  group('keywrap.json', () {
    final v = load('keywrap.json');
    for (final c in list(v, 'wrap')) {
      test('wrap: ${c['name']}', () {
        final wrapped = wrapKey(
          wrappingKey: h(c['wrapping_key']),
          key: h(c['key']),
          kid: c['kid'] as String,
          slotType: c['slot_type'] as String,
          scopeId: h(c['scope_id']),
          nonce: h(c['nonce']),
        );
        expect(hex(wrapped), c['wrapped']);
        expect(parseWrappedKeyHeader(wrapped).kid, c['kid']);
        final key = unwrapKey(
          wrappingKey: h(c['wrapping_key']),
          wrapped: wrapped,
          slotType: c['slot_type'] as String,
          scopeId: h(c['scope_id']),
        );
        expect(hex(key), c['key']);
      });
    }
    for (final c in list(v, 'wrap_invalid')) {
      test('wrap invalid: ${c['name']}', () {
        expectError(
          () => unwrapKey(
            wrappingKey: h(c['wrapping_key']),
            wrapped: h(c['wrapped']),
            slotType: c['slot_type'] as String,
            scopeId: h(c['scope_id']),
          ),
          c['error'],
        );
      });
    }
    for (final c in list(v, 'password_slot')) {
      test(c['name'] as String, () {
        final slot = createPasswordSlot(
          password: c['password'] as String,
          amk: h(c['amk']),
          accountId: h(c['account_id']),
          params: params(c),
          nonce: h(c['nonce']),
          allowWeakForTesting: true,
        );
        expect(hex(slot), c['slot']);
        expect(
          hex(
            openPasswordSlot(
              password: c['password'] as String,
              slot: slot,
              accountId: h(c['account_id']),
            ),
          ),
          c['amk'],
        );
      });
    }
    for (final c in list(v, 'password_slot_invalid')) {
      test('password slot invalid: ${c['name']}', () {
        expectError(
          () => openPasswordSlot(
            password: c['password'] as String,
            slot: h(c['slot']),
            accountId: h(c['account_id']),
          ),
          c['error'],
        );
      });
    }
    for (final c in list(v, 'pin_slot')) {
      test(c['name'] as String, () {
        final slot = createPinSlot(
          pin: c['pin'] as String,
          amk: h(c['amk']),
          accountId: h(c['account_id']),
          params: params(c),
          nonce: h(c['nonce']),
        );
        expect(hex(slot), c['slot']);
        expect(
          hex(
            openPinSlot(
              pin: c['pin'] as String,
              slot: slot,
              accountId: h(c['account_id']),
            ),
          ),
          c['amk'],
        );
      });
    }
    for (final c in list(v, 'pin_slot_invalid')) {
      test('pin slot invalid: ${c['name']}', () {
        expectError(
          () => openPinSlot(
            pin: c['pin'] as String,
            slot: h(c['slot']),
            accountId: h(c['account_id']),
          ),
          c['error'],
        );
      });
    }
    for (final c in list(v, 'passkey_slot')) {
      test(c['name'] as String, () {
        expect(hex(derivePasskeyKek(h(c['prf_output']))), c['kek']);
        final slot = createPasskeySlot(
          prfOutput: h(c['prf_output']),
          prfSalt: h(c['prf_salt']),
          rpId: c['rp_id'] as String,
          credentialId: h(c['credential_id']),
          amk: h(c['amk']),
          accountId: h(c['account_id']),
          nonce: h(c['nonce']),
        );
        expect(hex(slot), c['slot']);
        final parsed = parsePasskeySlot(slot);
        expect(hex(parsed.prfSalt), c['prf_salt']);
        expect(parsed.rpId, c['rp_id']);
        expect(hex(parsed.credentialId), c['credential_id']);
        expect(
          hex(
            openPasskeySlot(
              prfOutput: h(c['prf_output']),
              slot: slot,
              accountId: h(c['account_id']),
            ),
          ),
          c['amk'],
        );
      });
    }
    for (final c in list(v, 'passkey_slot_invalid')) {
      test('passkey slot invalid: ${c['name']}', () {
        expectError(
          () => openPasskeySlot(
            prfOutput: h(c['prf_output']),
            slot: h(c['slot']),
            accountId: h(c['account_id']),
          ),
          c['error'],
        );
      });
    }
    for (final c in list(v, 'windows_hello_item')) {
      test(c['name'] as String, () {
        expect(hex(deriveWindowsHelloKek(h(c['signature']))), c['kek']);
        final item = createWindowsHelloItem(
          signature: h(c['signature']),
          challenge: h(c['challenge']),
          secret: h(c['secret']),
          nonce: h(c['nonce']),
        );
        expect(hex(item), c['item']);
        expect(hex(parseWindowsHelloItem(item).challenge), c['challenge']);
        expect(
          hex(openWindowsHelloItem(signature: h(c['signature']), item: item)),
          c['secret'],
        );
      });
    }
    for (final c in list(v, 'windows_hello_item_invalid')) {
      test('windows hello item invalid: ${c['name']}', () {
        expectError(
          () => openWindowsHelloItem(
            signature: h(c['signature']),
            item: h(c['item']),
          ),
          c['error'],
        );
      });
    }
    for (final c in list(v, 'recovery_slot')) {
      test(c['name'] as String, () {
        final rkek = deriveRecoveryKek(mnemonicToSeed(c['mnemonic'] as String));
        expect(hex(rkek), c['recovery_kek']);
        final slot = createRecoverySlot(
          recoveryKek: rkek,
          amk: h(c['amk']),
          accountId: h(c['account_id']),
          nonce: h(c['nonce']),
        );
        expect(hex(slot), c['slot']);
        expect(
          hex(
            openRecoverySlot(
              recoveryKek: rkek,
              slot: slot,
              accountId: h(c['account_id']),
            ),
          ),
          c['amk'],
        );
      });
    }
    for (final c in list(v, 'keyset')) {
      test(c['name'] as String, () {
        final ks = decodeAccountKeyset(h(c['encoded']));
        expect(hex(ks.identitySeed), c['identity_seed']);
        expect(hex(ks.pqSharingSeed), c['pq_sharing_seed']);
        expect(hex(ks.pqIdentitySeed), c['pq_identity_seed']);
        expect(hex(ks.identityPublicKey), c['identity_public_key']);
        expect(hex(ks.identitySecretKey), c['identity_secret_key']);
        expect(hex(ks.pqSharingPublicKey), c['pq_sharing_public_key']);
        expect(hex(ks.pqIdentityPublicKey), c['pq_identity_public_key']);
        expect(hex(encodeAccountKeyset(ks)), c['encoded']);
        final wrapped = wrapKey(
          wrappingKey: h(c['amk']),
          key: h(c['encoded']),
          kid: 'amk',
          slotType: slotKeyset,
          scopeId: h(c['account_id']),
          nonce: h(c['nonce']),
        );
        expect(hex(wrapped), c['wrapped']);
      });
    }
    for (final c in list(v, 'keyset_invalid')) {
      test(
        'keyset invalid: ${c['name']}',
        () =>
            expectError(() => decodeAccountKeyset(h(c['encoded'])), c['error']),
      );
    }
  });

  group('record.json', () {
    final v = load('record.json');
    RecordContext ctx(J c) => RecordContext(
      vaultId: h(c['vault_id']),
      recordId: h(c['record_id']),
      recordType: c['record_type'] as String,
      keyEpoch: i64(c['key_epoch']),
      rev: i64(c['rev']),
    );
    for (final c in list(v, 'cases')) {
      test(c['name'] as String, () {
        expect(hex(deriveRecordKey(h(c['vault_key']))), c['record_key']);
        expect(hex(recordAad(ctx(c))), c['aad']);
        final blob = encryptRecord(
          recordKey: h(c['record_key']),
          context: ctx(c),
          plaintext: h(c['plaintext']),
          nonce: h(c['nonce']),
        );
        expect(hex(blob), c['blob']);
        expect(
          hex(
            decryptRecord(
              recordKey: h(c['record_key']),
              context: ctx(c),
              blob: blob,
            ),
          ),
          c['plaintext'],
        );
      });
    }
    for (final c in list(v, 'invalid')) {
      test('invalid: ${c['name']}', () {
        expectError(
          () => decryptRecord(
            recordKey: h(c['record_key']),
            context: ctx(c),
            blob: h(c['blob']),
          ),
          c['error'],
        );
      });
    }
    test('size limit', () {
      final c = list(v, 'cases').first;
      encryptRecord(
        recordKey: h(c['record_key']),
        context: ctx(c),
        plaintext: Uint8List(v['max_plaintext_length'] as int),
      );
      for (final e in list(v, 'encrypt_invalid')) {
        expectError(
          () => encryptRecord(
            recordKey: h(c['record_key']),
            context: ctx(c),
            plaintext: Uint8List(e['plaintext_length'] as int),
          ),
          e['error'],
        );
      }
    });
  });

  group('file.json', () {
    final v = load('file.json');
    for (final c in list(v, 'cases')) {
      test(c['name'] as String, () {
        final data = encryptFile(
          dek: h(c['dek']),
          fileId: h(c['file_id']),
          plaintext: h(c['plaintext']),
          chunkSize: c['chunk_size'] as int,
          nonces: nonces(c),
        );
        expect(hex(data), c['data']);
        expect(
          hex(
            encodeFileHeader(
              h(c['file_id']),
              chunkSize: c['chunk_size'] as int,
            ),
          ),
          c['header'],
        );
        final r = decryptFile(dek: h(c['dek']), data: data);
        expect(hex(r.plaintext), c['plaintext']);
        expect(hex(r.fileId), c['file_id']);
        expect(r.chunkSize, c['chunk_size']);
      });
    }
    for (final c in list(v, 'large')) {
      test(c['name'] as String, () {
        final plaintext = pattern(c['plaintext_pattern_length'] as int);
        final data = encryptFile(
          dek: h(c['dek']),
          fileId: h(c['file_id']),
          plaintext: plaintext,
          chunkSize: c['chunk_size'] as int,
          nonces: nonces(c),
        );
        expect(data.length, c['data_length']);
        expect(hex(sha256(data)), c['data_sha256']);
        expect(decryptFile(dek: h(c['dek']), data: data).plaintext, plaintext);
      });
    }
    for (final c in list(v, 'invalid')) {
      test(
        'invalid: ${c['name']}',
        () => expectError(
          () => decryptFile(dek: h(c['dek']), data: h(c['data'])),
          c['error'],
        ),
      );
    }
    final ca = v['chunk_access'] as J;
    for (final c in list(ca, 'cases')) {
      test('chunk access ${c['index']}', () {
        final pt = decryptFileChunk(
          dek: h(ca['dek']),
          header: h(ca['header']),
          index: c['index'] as int,
          isFinal: c['is_final'] as bool,
          chunk: h(c['chunk']),
        );
        expect(hex(pt), c['plaintext']);
        expect(
          fileChunkOffset(
            parseFileHeader(h(ca['header'])).chunkSize,
            c['index'] as int,
          ),
          c['offset'],
        );
        final sealed = encryptFileChunk(
          dek: h(ca['dek']),
          header: h(ca['header']),
          index: c['index'] as int,
          isFinal: c['is_final'] as bool,
          chunk: h(c['plaintext']),
          nonce: Uint8List.sublistView(h(c['chunk']), 0, 24),
        );
        expect(hex(sealed), c['chunk']);
      });
    }
    for (final c in list(ca, 'invalid')) {
      test('chunk access invalid: ${c['name']}', () {
        expectError(
          () => decryptFileChunk(
            dek: h(ca['dek']),
            header: h(ca['header']),
            index: c['index'] as int,
            isFinal: c['is_final'] as bool,
            chunk: h(c['chunk']),
          ),
          c['error'],
        );
      });
    }
    test('random DEK round trip with default chunk size', () {
      final dek = generateKey();
      final pt = randomBytes(200000);
      final data = encryptFile(
        dek: dek,
        fileId: randomBytes(16),
        plaintext: pt,
      );
      expect(decryptFile(dek: dek, data: data).plaintext, pt);
    });
  });

  group('sharing.json', () {
    final v = load('sharing.json');
    for (final c in list(v, 'seal_pq')) {
      test(c['name'] as String, () {
        final pk = h(c['recipient_pq_public_key']);
        final sk = h(c['recipient_pq_secret_key']);
        final ad = h(c['context_ad']);
        expect(
          hex(openSealedBoxPq(h(c['sealed']), pk, sk, contextAd: ad)),
          c['plaintext'],
        );
        expect(
          hex(
            openSealedBoxPq(
              sealBoxPq(h(c['plaintext']), pk, contextAd: ad),
              pk,
              sk,
              contextAd: ad,
            ),
          ),
          c['plaintext'],
        );
      });
    }
    for (final c in list(v, 'seal_pq_invalid')) {
      test('seal_pq invalid: ${c['name']}', () {
        expectError(
          () => openSealedBoxPq(
            h(c['sealed']),
            h(c['recipient_pq_public_key']),
            h(c['recipient_pq_secret_key']),
            contextAd: h(c['context_ad']),
          ),
          c['error'],
        );
      });
    }
    VaultInviteV3Context ctx(J c) => VaultInviteV3Context(
      vaultId: h(c['vault_id']),
      keyEpoch: i64(c['key_epoch']),
      inviterIdentityPublicKey: h(c['inviter_identity_public_key']),
      inviterPqIdentityPublicKey: h(c['inviter_pq_identity_public_key']),
      recipientIdentityPublicKey: h(c['recipient_identity_public_key']),
      recipientPqSharingPublicKey: h(c['recipient_pq_sharing_public_key']),
    );
    for (final c in list(v, 'invite')) {
      test(c['name'] as String, () {
        expect(
          hex(
            encodeVaultKeyGrant(
              h(c['vault_id']),
              i64(c['key_epoch']),
              h(c['vault_key']),
            ),
          ),
          c['grant'],
        );
        expect(hex(vaultInviteV3Message(ctx(c), h(c['sealed']))), c['message']);
        expect(
          hex(
            signDetached(h(c['message']), h(c['inviter_identity_secret_key'])),
          ),
          c['signature'],
        );
        expect(
          hex(
            mldsa65Sign(
              h(c['message']),
              h(c['inviter_pq_identity_secret_key']),
              deterministic: true,
              publicKey: h(c['inviter_pq_identity_public_key']),
            ),
          ),
          c['pq_signature'],
        );
        final key = openVaultInviteV3(
          context: ctx(c),
          sealed: h(c['sealed']),
          signature: h(c['signature']),
          pqSignature: h(c['pq_signature']),
          recipientPqSharingSecretKey: h(c['recipient_pq_sharing_secret_key']),
        );
        expect(hex(key), c['vault_key']);
        final fresh = createVaultInviteV3(
          context: ctx(c),
          vaultKey: h(c['vault_key']),
          inviterIdentitySecretKey: h(c['inviter_identity_secret_key']),
          inviterPqIdentitySecretKey: h(c['inviter_pq_identity_secret_key']),
        );
        final key2 = openVaultInviteV3(
          context: ctx(c),
          sealed: fresh.sealed,
          signature: fresh.signature,
          pqSignature: fresh.pqSignature,
          recipientPqSharingSecretKey: h(c['recipient_pq_sharing_secret_key']),
        );
        expect(hex(key2), c['vault_key']);
      });
    }
    for (final c in list(v, 'invite_invalid')) {
      test('invite invalid: ${c['name']}', () {
        expectError(
          () => openVaultInviteV3(
            context: ctx(c),
            sealed: h(c['sealed']),
            signature: h(c['signature']),
            pqSignature: h(c['pq_signature']),
            recipientPqSharingSecretKey: h(
              c['recipient_pq_sharing_secret_key'],
            ),
          ),
          c['error'],
        );
      });
    }
  });

  group('identity.json', () {
    final v = load('identity.json');
    for (final c in list(v, 'safety_number')) {
      test('safety number ${c['safety_number']}', () {
        expect(
          safetyNumberV2(
            h(c['key_a']),
            h(c['pq_key_a']),
            h(c['key_b']),
            h(c['pq_key_b']),
          ),
          c['safety_number'],
        );
      });
    }
    for (final c in list(v, 'liso_id')) {
      test(
        'liso id ${c['liso_id']}',
        () => expect(
          lisoId(h(c['identity_public_key']), h(c['pq_identity_public_key'])),
          c['liso_id'],
        ),
      );
    }
  });

  group('signatures.json', () {
    final v = load('signatures.json');
    for (final c in list(v, 'rfc8032')) {
      test(c['name'] as String, () {
        final kp = signingKeyPairFromSeed(h(c['seed']));
        expect(hex(kp.publicKey), c['public_key']);
        expect(
          hex(signDetached(h(c['message']), kp.secretKey)),
          c['signature'],
        );
        expect(
          verifyDetached(h(c['signature']), h(c['message']), kp.publicKey),
          isTrue,
        );
      });
    }
    EnrollmentStatement stmt(J c) => EnrollmentStatement(
      accountId: h(c['account_id']),
      deviceId: h(c['device_id']),
      devicePublicKey: h(c['device_public_key']),
      platform: c['platform'] as String,
      createdAtMs: i64(c['created_at_ms']),
    );
    for (final c in list(v, 'enrollment')) {
      test(c['name'] as String, () {
        final kp = signingKeyPairFromSeed(h(c['identity_seed']));
        expect(hex(kp.publicKey), c['identity_public_key']);
        expect(hex(enrollmentStatementBytes(stmt(c))), c['message']);
        expect(hex(signEnrollment(stmt(c), kp.secretKey)), c['signature']);
        expect(
          verifyEnrollment(stmt(c), h(c['signature']), kp.publicKey),
          isTrue,
        );
      });
    }
    for (final c in list(v, 'enrollment_invalid')) {
      test('enrollment invalid: ${c['name']}', () {
        expect(
          verifyEnrollment(
            stmt(c),
            h(c['signature']),
            h(c['identity_public_key']),
          ),
          c['valid'],
        );
      });
    }
    AuthChallenge ch(J c) => AuthChallenge(
      purpose: c['purpose'] as String,
      serverOrigin: c['server_origin'] as String,
      subjectId: h(c['subject_id']),
      challenge: h(c['challenge']),
      expiresAtMs: i64(c['expires_at_ms']),
    );
    for (final c in list(v, 'challenge')) {
      test(c['name'] as String, () {
        final kp = signingKeyPairFromSeed(h(c['signer_seed']));
        expect(hex(kp.publicKey), c['public_key']);
        expect(hex(challengeBytes(ch(c))), c['message']);
        expect(hex(signChallenge(ch(c), kp.secretKey)), c['signature']);
        expect(verifyChallenge(ch(c), h(c['signature']), kp.publicKey), isTrue);
      });
    }
    for (final c in list(v, 'challenge_invalid')) {
      test('challenge invalid: ${c['name']}', () {
        expect(
          verifyChallenge(ch(c), h(c['signature']), h(c['public_key'])),
          c['valid'],
        );
      });
    }
  });

  group('export.json', () {
    final v = load('export.json');
    for (final c in list(v, 'cases')) {
      test(c['name'] as String, () {
        final data = encryptExport(
          passphrase: c['passphrase'] as String,
          params: params(c),
          exportId: h(c['export_id']),
          plaintext: h(c['plaintext']),
          chunkSize: c['chunk_size'] as int,
          nonces: nonces(c),
          allowWeakForTesting: true,
        );
        expect(hex(data), c['data']);
        expect(
          hex(
            encodeExportHeader(
              params(c),
              h(c['export_id']),
              chunkSize: c['chunk_size'] as int,
            ),
          ),
          c['header'],
        );
        final r = decryptExport(
          passphrase: c['passphrase'] as String,
          data: data,
        );
        expect(hex(r.plaintext), c['plaintext']);
        expect(hex(r.exportId), c['export_id']);
        expect(r.params, params(c));
      });
    }
    for (final c in list(v, 'invalid')) {
      test('invalid: ${c['name']}', () {
        expectError(
          () => decryptExport(
            passphrase: c['passphrase'] as String,
            data: h(c['data']),
          ),
          c['error'],
        );
      });
    }
  });

  group('cipher-tool.json', () {
    final v = load('cipher-tool.json');
    CipherToolKey key(J c) => c['mode'] == 'amk'
        ? CipherToolAmkKey(h(c['amk']))
        : CipherToolPassphraseKey(c['passphrase'] as String, params(c));
    Uint8List? amkOf(J c) => c.containsKey('amk') ? h(c['amk']) : null;
    for (final c in list(v, 'text')) {
      test('text: ${c['name']}', () {
        final armored = cipherToolEncryptText(
          key: key(c),
          text: c['text'] as String,
          nonce: h(c['nonce']),
          allowWeakForTesting: true,
        );
        expect(armored, c['armored']);
        expect(
          cipherToolDecryptText(
            armored: armored,
            amk: amkOf(c),
            passphrase: c['passphrase'],
          ),
          c['text'],
        );
      });
    }
    for (final c in list(v, 'text_invalid')) {
      test('text invalid: ${c['name']}', () {
        expectError(
          () => cipherToolDecryptText(
            armored: c['armored'] as String,
            amk: amkOf(c),
            passphrase: c['passphrase'],
          ),
          c['error'],
        );
      });
    }
    for (final c in list(v, 'file')) {
      test('file: ${c['name']}', () {
        final data = cipherToolEncryptFile(
          key: key(c),
          fileId: h(c['file_id']),
          plaintext: h(c['plaintext']),
          chunkSize: c['chunk_size'] as int,
          nonces: nonces(c),
          allowWeakForTesting: true,
        );
        expect(hex(data), c['data']);
        final r = cipherToolDecryptFile(
          data: data,
          amk: amkOf(c),
          passphrase: c['passphrase'],
        );
        expect(hex(r.plaintext), c['plaintext']);
        expect(hex(r.fileId), c['file_id']);
      });
    }
    for (final c in list(v, 'file_invalid')) {
      test('file invalid: ${c['name']}', () {
        expectError(
          () => cipherToolDecryptFile(
            data: h(c['data']),
            amk: amkOf(c),
            passphrase: c['passphrase'],
          ),
          c['error'],
        );
      });
    }
    for (final c in list(v, 'detect')) {
      test('detect ${c['format']}', () {
        final f = c.containsKey('input_text')
            ? detectFormatText(c['input_text'] as String)
            : detectFormatBytes(h(c['input_hex']));
        expect(f.name, c['format']);
      });
    }
  });

  group('emergency-kit.json', () {
    final v = load('emergency-kit.json');
    for (final c in list(v, 'cases')) {
      test(c['name'] as String, () {
        final kit = encodeEmergencyKit(
          EmergencyKit(
            accountId: h(c['account_id']),
            entropy: h(c['entropy']),
            serverUrl: c['server_url'] as String,
          ),
        );
        expect(kit, c['kit']);
        final d = decodeEmergencyKit(kit);
        expect(hex(d.accountId), c['account_id']);
        expect(hex(d.entropy), c['entropy']);
        expect(d.serverUrl, c['server_url']);
        expect(d.mnemonic, c['mnemonic']);
      });
    }
    for (final c in list(v, 'invalid')) {
      test(
        'invalid: ${c['name']}',
        () => expectError(
          () => decodeEmergencyKit(c['kit'] as String),
          c['error'],
        ),
      );
    }
  });

  group('pqc.json', () {
    final v = load('pqc.json');
    test(
      'decodes keyset_v4 and bob_keyset_v4 with exact PQ keys and Liso ID',
      () {
        for (final field in ['keyset_v4', 'bob_keyset_v4']) {
          final kv = v[field] as J;
          final ks = decodeAccountKeyset(h(kv['encoded']));
          expect(hex(ks.pqSharingPublicKey), kv['pq_sharing_public_key']);
          expect(hex(ks.pqIdentityPublicKey), kv['pq_identity_public_key']);
          expect(
            lisoId(ks.identityPublicKey, ks.pqIdentityPublicKey),
            kv['liso_id'],
          );
        }
      },
    );
    test('opens committed SealPQ vector', () {
      final s = v['seal_pq'] as J;
      final pt = openSealedBoxPq(
        h(s['sealed']),
        h(s['recipient_pq_public_key']),
        h(s['recipient_pq_secret_key']),
        contextAd: h(s['context_ad']),
      );
      expect(hex(pt), s['plaintext']);
    });
    for (final c in list(v, 'seal_pq_invalid')) {
      test('seal_pq invalid: ${c['name']}', () {
        final s = v['seal_pq'] as J;
        expectError(
          () => openSealedBoxPq(
            h(c['sealed']),
            h(s['recipient_pq_public_key']),
            h(s['recipient_pq_secret_key']),
            contextAd: h(c['context_ad']),
          ),
          c['error'],
        );
      });
    }
    for (final c in list(v, 'mldsa65_keygen')) {
      test('mldsa65_keygen: ${c['name']}', () {
        final kp = mldsa65KeyPairFromSeed(h(c['seed']));
        expect(hex(kp.publicKey), c['public_key']);
        expect(hex(sha256(kp.secretKey)), c['secret_key_sha256']);
      });
    }
    final mSign = v['mldsa65_sign'] as J;
    for (final c in list(mSign, 'cases')) {
      test('mldsa65_sign: ${c['name']}', () {
        final kp = mldsa65KeyPairFromSeed(h(mSign['seed']));
        expect(hex(kp.publicKey), mSign['public_key']);
        expect(hex(sha256(kp.secretKey)), mSign['secret_key_sha256']);
        final sig = mldsa65Sign(
          h(c['message']),
          kp.secretKey,
          deterministic: true,
          publicKey: kp.publicKey,
        );
        expect(hex(sig), c['signature']);
        expect(mldsa65Verify(sig, h(c['message']), kp.publicKey), isTrue);
      });
    }
    test('matches PQ recovery auth derivation', () {
      final r = v['pq_recovery_auth'] as J;
      expect(
        hex(derivePqRecoveryAuthKeyPair(h(r['seed'])).publicKey),
        r['pq_recovery_auth_public_key'],
      );
    });
    test('opens Invite v3 (with stored_entry_b64url) and Safety Number v2', () {
      final alice = decodeAccountKeyset(h((v['keyset_v4'] as J)['encoded']));
      final bob = decodeAccountKeyset(h((v['bob_keyset_v4'] as J)['encoded']));
      final i3 = v['invite_v3'] as J;
      expect(
        hex(
          openVaultInviteV3(
            context: VaultInviteV3Context(
              vaultId: h(i3['vault_id']),
              keyEpoch: i64(i3['key_epoch']),
              inviterIdentityPublicKey: alice.identityPublicKey,
              inviterPqIdentityPublicKey: alice.pqIdentityPublicKey,
              recipientIdentityPublicKey: bob.identityPublicKey,
              recipientPqSharingPublicKey: bob.pqSharingPublicKey,
            ),
            sealed: h(i3['sealed']),
            signature: h(i3['signature']),
            pqSignature: h(i3['pq_signature']),
            recipientPqSharingSecretKey: bob.pqSharingSecretKey,
          ),
        ),
        i3['vault_key'],
      );
      expect(
        fromBase64Url(i3['stored_entry_b64url'] as String),
        concatBytes([
          Uint8List.fromList([0x03]),
          h(i3['sealed']),
          h(i3['signature']),
          h(i3['pq_signature']),
        ]),
      );
      expect(
        safetyNumberV2(
          alice.identityPublicKey,
          alice.pqIdentityPublicKey,
          bob.identityPublicKey,
          bob.pqIdentityPublicKey,
        ),
        (v['safety_number_v2'] as J)['expected'],
      );
    });
    for (final c in list(v, 'keyset_pq_invalid')) {
      test(
        'keyset pq invalid: ${c['name']}',
        () =>
            expectError(() => decodeAccountKeyset(h(c['encoded'])), c['error']),
      );
    }
    for (final c in list(v, 'invite_v3_invalid')) {
      test('invite v3 invalid: ${c['name']}', () {
        final alice = decodeAccountKeyset(h((v['keyset_v4'] as J)['encoded']));
        final bob = decodeAccountKeyset(
          h((v['bob_keyset_v4'] as J)['encoded']),
        );
        expectError(
          () => openVaultInviteV3(
            context: VaultInviteV3Context(
              vaultId: h((v['invite_v3'] as J)['vault_id']),
              keyEpoch: i64(c['key_epoch']),
              inviterIdentityPublicKey: alice.identityPublicKey,
              inviterPqIdentityPublicKey: alice.pqIdentityPublicKey,
              recipientIdentityPublicKey: bob.identityPublicKey,
              recipientPqSharingPublicKey: bob.pqSharingPublicKey,
            ),
            sealed: h(c['sealed']),
            signature: h(c['signature']),
            pqSignature: h(c['pq_signature']),
            recipientPqSharingSecretKey: bob.pqSharingSecretKey,
          ),
          c['error'],
        );
      });
    }
  });

  group('agent-approval.json', () {
    final v = load('agent-approval.json');
    AgentApprovalContext ctxOf(J c) => AgentApprovalContext(
      accountId: uuidToBytes(c['account_id'] as String),
      approvalId: uuidToBytes(c['approval_id'] as String),
      requesterDeviceId: uuidToBytes(c['requester_device_id'] as String),
      expiresAtMs: c['expires_at'] as int,
    );
    HybridSignature sigOf(J c) => HybridSignature(
      ed25519: h(c['signature']),
      mldsa65: h(c['pq_signature']),
    );
    AgentApprovalAnswerStatement st(J c) =>
        AgentApprovalAnswerStatement.fromJson(c['statement'] as J);
    final approver = v['approver'] as J;
    final wrong = v['wrong_signer'] as J;
    final r = v['request'] as J;

    test('derives the approval key', () {
      expect(hex(deriveAgentApprovalKey(h(v['amk']))), v['approval_key']);
    });

    test('seals and opens the request', () {
      final ctx = ctxOf(r['context'] as J);
      expect(hex(agentApprovalAad(ctx)), r['aad']);
      final plaintext = encodeAgentApprovalRequest(r['json'] as J);
      expect(fromUtf8(plaintext), r['plaintext_text']);
      final sealed = sealAgentApprovalRequest(
        approvalKey: h(v['approval_key']),
        context: ctx,
        plaintext: plaintext,
        nonce: h(r['nonce']),
      );
      expect(hex(sealed.ciphertext), r['ciphertext']);
      expect(hex(sealed.requestHash), r['request_hash']);
      final opened = openAgentApprovalRequest(
        approvalKey: h(v['approval_key']),
        context: ctx,
        nonce: h(r['nonce']),
        ciphertext: h(r['ciphertext']),
      );
      expect(fromUtf8(opened.plaintext), r['plaintext_text']);
      expect(opened.request, r['json']);
      expect(hex(opened.requestHash), r['request_hash']);
    });

    for (final c in list(v, 'open_invalid')) {
      test('open invalid: ${c['name']}', () {
        expectError(
          () => openAgentApprovalRequest(
            approvalKey: h(c['approval_key']),
            context: ctxOf(c['context'] as J),
            nonce: h(c['nonce']),
            ciphertext: h(c['ciphertext']),
          ),
          c['error'],
        );
      });
    }

    for (final c in list(v, 'seal_invalid')) {
      test('seal invalid: ${c['name']}', () {
        expectError(
          () => sealAgentApprovalRequest(
            approvalKey: h(v['approval_key']),
            context: ctxOf(r['context'] as J),
            plaintext: h(c['plaintext']),
            nonce: h(r['nonce']),
          ),
          c['error'],
        );
      });
    }

    test('approver keys come from the seeds', () {
      expect(
        hex(signingKeyPairFromSeed(h(approver['ed25519_seed'])).publicKey),
        approver['public_key'],
      );
      expect(
        hex(mldsa65KeyPairFromSeed(h(approver['pq_seed'])).publicKey),
        approver['pq_public_key'],
      );
    });

    for (final c in list(v, 'answers')) {
      test('answer: ${c['name']}', () {
        final s = st(c);
        final ed = signingKeyPairFromSeed(h(approver['ed25519_seed']));
        final pq = mldsa65KeyPairFromSeed(h(approver['pq_seed']));
        expect(
          fromUtf8(agentApprovalAnswerSigningBytes(s)),
          c['signing_string'],
        );
        final sig = signAgentApprovalAnswer(
          s,
          ed.secretKey,
          pq.secretKey,
          deterministic: true,
        );
        expect(hex(sig.ed25519), c['signature']);
        expect(hex(sig.mldsa65), c['pq_signature']);
        expect(
          verifyAgentApprovalAnswer(
            s,
            sigOf(c),
            h(approver['public_key']),
            h(approver['pq_public_key']),
          ),
          isTrue,
        );
        expect(
          verifyAgentApprovalAnswer(
            s,
            sigOf(c),
            h(wrong['public_key']),
            h(wrong['pq_public_key']),
          ),
          isFalse,
        );
        expect(
          agentApprovalRequestHashMatches(s, h(r['request_hash'])),
          isTrue,
        );
      });
    }

    final approve = list(v, 'answers').first;
    for (final c in list(v, 'verify_invalid')) {
      test('verify invalid: ${c['name']}', () {
        expect(
          verifyAgentApprovalAnswer(
            st(c),
            sigOf(approve),
            h(approver['public_key']),
            h(approver['pq_public_key']),
          ),
          c['valid'],
        );
      });
    }

    for (final c in list(v, 'statement_invalid')) {
      test('statement invalid: ${c['name']}', () {
        final s = st(c);
        expectError(() => agentApprovalAnswerSigningBytes(s), c['error']);
        expect(
          verifyAgentApprovalAnswer(
            s,
            sigOf(approve),
            h(approver['public_key']),
            h(approver['pq_public_key']),
          ),
          isFalse,
        );
      });
    }

    final tvi = v['trust_verify_invalid'] as J;
    for (final c in list(tvi, 'cases')) {
      test('trust answer invalid: ${c['name']}', () {
        expect(
          verifyAgentApprovalAnswer(
            st(c),
            sigOf(tvi),
            h(approver['public_key']),
            h(approver['pq_public_key']),
          ),
          isFalse,
        );
      });
    }

    test('stored agent trust: key and MAC (SPEC §15.12)', () {
      final t = v['trust'] as J;
      expect(t['label'], agentTrustLabel);
      final key = agentTrustKey(h(v['amk']));
      expect(toHex(key), t['trust_key']);
      final account = h(t['account_id']);
      final mac = agentTrustMac(
        key,
        accountId: account,
        profile: t['profile'] as String,
        policyHash: t['policy_hash'] as String,
        untilMs: t['until_ms'] as int,
      );
      expect(toHex(mac), t['mac']);
      for (final c in list(t, 'invalid')) {
        expect(
          verifyAgentTrustMac(
            key,
            mac,
            accountId: account,
            profile: (c['profile'] ?? t['profile']) as String,
            policyHash: (c['policy_hash'] ?? t['policy_hash']) as String,
            untilMs: (c['until_ms'] ?? t['until_ms']) as int,
          ),
          isFalse,
          reason: c['name'] as String,
        );
      }
    });
  });
}
