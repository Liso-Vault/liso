// SPDX-License-Identifier: Apache-2.0
// Post-quantum-only Dart SDK tests (Section 2.3 + Audit C4b/C4c/C6d).
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_sdk/src/core/wire_formats.dart';
import 'package:test/test.dart';

import 'support.dart';

http.Response _json(int status, Object body) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json'},
);

Map<String, Object?> _lookupJson(String accountId, cr.AccountKeyset ks) {
  final binding = signKeyBinding(accountId: accountId, keyset: ks);
  return {
    'account_id': accountId,
    'liso_id': wireLisoId(ks.identityPublicKey, ks.pqIdentityPublicKey),
    'identity_pubkey': cr.toBase64Url(ks.identityPublicKey),
    'pq_sharing_pubkey': cr.toBase64Url(ks.pqSharingPublicKey),
    'pq_identity_pubkey': cr.toBase64Url(ks.pqIdentityPublicKey),
    'key_binding_sig': binding.keyBindingSig,
    'pq_key_binding_sig': binding.pqKeyBindingSig,
  };
}

void main() {
  setUpAll(cr.ready);

  group('Account creation, 24-word default, keyset v4, DeviceSeed v2 & wiping', () {
    test('defaults to 24-word phrase, generates v4 keyset, v2 key binding & DeviceSeed v2', () async {
      final store = MemoryLocalStore();
      final keyStore = InMemorySecureKeyStore();
      final liso = await openLiso(store: store, keyStore: keyStore);
      addTearDown(liso.close);

      expect(Liso.generateRecoveryPhrase().split(' '), hasLength(24));

      final phrase = await liso.createAccount(password: 'correct horse');
      expect(phrase.split(' '), hasLength(24));
      expect(Liso.validateRecoveryPhrase(phrase), isTrue);
      expect(await liso.verifyRecoveryPhrase(phrase), isTrue);

      final info = liso.account!.info;
      expect(
        verifyKeyBinding(
          accountId: info.accountId,
          identityPubkey: info.identityPubkey,
          pqSharingPubkey: info.pqSharingPubkey,
          pqIdentityPubkey: info.pqIdentityPubkey,
          keyBindingSig: info.keyBindingSig,
          pqKeyBindingSig: info.pqKeyBindingSig,
        ),
        isTrue,
      );
      expect(
        info.lisoId,
        wireLisoId(liso.keys.identityPublicKey, liso.keys.pqIdentityPublicKey),
      );

      // DeviceSeed v2 stored in keystore (65 bytes, version 0x02).
      final deviceSeed = await keyStore.read(
        'liso.device_key.${liso.accountId}',
      );
      expect(deviceSeed, isNotNull);
      expect(deviceSeed!.length, deviceSeedV2Length);
      expect(deviceSeed[0], deviceSeedVersion);

      // rotateRecoveryPhrase also defaults to 24 words.
      final rotated = await liso.rotateRecoveryPhrase();
      expect(rotated.split(' '), hasLength(24));
      expect(await liso.verifyRecoveryPhrase(rotated), isTrue);
      expect(await liso.verifyRecoveryPhrase(phrase), isFalse);

      // lock() wipes AMK and all classical + PQ secret keys & seeds in memory.
      final amk = liso.keys.amk;
      final ks = liso.keys.keyset;
      await liso.lock();
      expect(amk.every((b) => b == 0), isTrue);
      expect(ks.identitySeed.every((b) => b == 0), isTrue);
      expect(ks.identitySecretKey.every((b) => b == 0), isTrue);
      expect(ks.pqSharingSeed.every((b) => b == 0), isTrue);
      expect(ks.pqSharingSecretKey.every((b) => b == 0), isTrue);
      expect(ks.pqIdentitySeed.every((b) => b == 0), isTrue);
      expect(ks.pqIdentitySecretKey.every((b) => b == 0), isTrue);
    });

    test(
      'still accepts 12-word recovery phrases for creation and verification',
      () async {
        final liso = await openLiso();
        addTearDown(liso.close);

        final phrase12 = await liso.createAccount(
          password: 'correct horse',
          words: 12,
        );
        expect(phrase12.split(' '), hasLength(12));
        expect(Liso.validateRecoveryPhrase(phrase12), isTrue);
        expect(await liso.verifyRecoveryPhrase(phrase12), isTrue);
      },
    );
  });

  group('Audit C4b & C4c: kdfFromWire bounds and client DoS caps', () {
    final validSalt = cr.toBase64Url(Uint8List(16)..fillRange(0, 16, 7));

    test('accepts valid params up to the client cap (256 MiB, t <= 6)', () {
      final p = kdfFromWire(
        KdfParams(mKib: 262144, t: 6, p: 1, salt: validSalt),
      );
      expect(p.memKib, 262144);
      expect(p.iterations, 6);
      expect(p.parallelism, 1);
      expect(p.salt, hasLength(16));
    });

    test('rejects out-of-bounds and over-cap KDF params as unsupported', () {
      for (final bad in [
        KdfParams(mKib: 7, t: 1, p: 1, salt: validSalt), // below min 8
        KdfParams(
          mKib: 262145,
          t: 1,
          p: 1,
          salt: validSalt,
        ), // above client cap 256 MiB
        KdfParams(mKib: 1048577, t: 1, p: 1, salt: validSalt), // above spec max
        KdfParams(mKib: 65536, t: 0, p: 1, salt: validSalt), // t < 1
        KdfParams(
          mKib: 65536,
          t: 7,
          p: 1,
          salt: validSalt,
        ), // above client cap t <= 6
        KdfParams(mKib: 65536, t: 11, p: 1, salt: validSalt), // above spec max
        KdfParams(mKib: 65536, t: 2, p: 2, salt: validSalt), // p != 1
      ]) {
        expect(
          () => kdfFromWire(bad),
          throwsA(
            isA<cr.LisoCryptoException>().having(
              (e) => e.code,
              'code',
              cr.LisoErrorCode.unsupported,
            ),
          ),
          reason: 'm=${bad.mKib} t=${bad.t} p=${bad.p}',
        );
      }
    });

    test('rejects bad salt encoding or wrong length as malformed', () {
      for (final salt in [
        'not!base64',
        cr.toBase64Url(Uint8List(15)),
        cr.toBase64Url(Uint8List(17)),
      ]) {
        expect(
          () => kdfFromWire(KdfParams(mKib: 65536, t: 2, p: 1, salt: salt)),
          throwsA(
            isA<cr.LisoCryptoException>().having(
              (e) => e.code,
              'code',
              cr.LisoErrorCode.malformed,
            ),
          ),
        );
      }
    });

    test('unlockWithPassword reports LisoUnsupportedException when server slot exceeds client cap', () async {
      final store = MemoryLocalStore();
      final keyStore = InMemorySecureKeyStore();
      final liso = await openLiso(store: store, keyStore: keyStore);
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw');
      await liso.lock();

      // Mutate stored password slot KDF to exceed client cap (m_kib = 524288).
      final acc = liso.account!;
      final oldSlot = acc.info.bundle.slots.firstWhere(
        (s) => s.type == SlotType.password,
      );
      final overCapSlot = AccountSlot(
        type: SlotType.password,
        wrappedAmk: oldSlot.wrappedAmk,
        kdf: KdfParams(mKib: 524288, t: 3, p: 1, salt: oldSlot.kdf!.salt),
      );
      acc.info = AccountInfo(
        accountId: acc.info.accountId,
        lisoId: acc.info.lisoId,
        identityPubkey: acc.info.identityPubkey,
        recoveryAuthPubkey: acc.info.recoveryAuthPubkey,
        pqSharingPubkey: acc.info.pqSharingPubkey,
        pqIdentityPubkey: acc.info.pqIdentityPubkey,
        pqRecoveryAuthPubkey: acc.info.pqRecoveryAuthPubkey,
        keyBindingSig: acc.info.keyBindingSig,
        pqKeyBindingSig: acc.info.pqKeyBindingSig,
        bundle: AccountBundle(
          slots: [
            for (final s in acc.info.bundle.slots)
              if (s.type == SlotType.password) overCapSlot else s,
          ],
          wrappedKeyset: acc.info.bundle.wrappedKeyset,
        ),
        bundleVersion: acc.info.bundleVersion,
        isAdmin: acc.info.isAdmin,
        createdAt: acc.info.createdAt,
      );
      await acc.save(store);

      await expectLater(
        liso.unlockWithPassword('pw'),
        throwsA(isA<LisoUnsupportedException>()),
      );
    });
  });

  group('Identity directory key binding & key-swap refusal', () {
    test('verifies both key_binding and key_binding_pq on lookup and refuses key swaps', () async {
      final store = MemoryLocalStore();
      await store.open();
      final ksA = cr.generateAccountKeyset();
      final ksB = cr.generateAccountKeyset();
      const accId = '0190a5b0-0000-7000-8000-0000000000aa';

      var responseBody = _lookupJson(accId, ksA);
      final api = ApiClient(
        serverUrl: Uri.parse('https://sync.example'),
        tokenProvider: ({bool forceRefresh = false}) async => 'tok',
        httpClient: MockClient((_) async => _json(200, responseBody)),
      );
      final dir = IdentityDirectory(store: store, api: api);

      // Valid lookup pins both Ed25519 + ML-DSA-65 + X-Wing keys.
      final pinned = await dir.refresh(accId);
      expect(pinned.identityPubkey, cr.toBase64Url(ksA.identityPublicKey));
      expect(pinned.pqIdentityPubkey, cr.toBase64Url(ksA.pqIdentityPublicKey));
      expect(pinned.pqSharingPubkey, cr.toBase64Url(ksA.pqSharingPublicKey));

      // Tampered Ed25519 key_binding_sig is refused.
      responseBody = {
        ..._lookupJson(accId, ksA),
        'key_binding_sig': cr.toBase64Url(Uint8List(64)),
      };
      await expectLater(
        dir.refresh(accId),
        throwsA(isA<LisoSecurityException>()),
      );

      // Tampered ML-DSA-65 pq_key_binding_sig is refused.
      responseBody = {
        ..._lookupJson(accId, ksA),
        'pq_key_binding_sig': cr.toBase64Url(
          Uint8List(cr.mldsa65SignatureBytes),
        ),
      };
      await expectLater(
        dir.refresh(accId),
        throwsA(isA<LisoSecurityException>()),
      );

      // Swapped pq_sharing_pubkey (even with valid binding from another keyset) triggers changed.
      responseBody = _lookupJson(accId, ksB);
      await expectLater(
        dir.refresh(accId),
        throwsA(isA<LisoIdentityChangedException>()),
      );
      expect(await dir.trust(accId), IdentityTrust.changed);

      // lookupLisoId also verifies both key bindings and hybrid Liso ID.
      final ksC = cr.generateAccountKeyset();
      const accC = '0190a5b0-0000-7000-8000-0000000000cc';
      responseBody = _lookupJson(accC, ksC);
      final found = await dir.lookupLisoId(
        cr.lisoId(ksC.identityPublicKey, ksC.pqIdentityPublicKey),
      );
      expect(found.accountId, accC);
      expect(found.verified, isTrue);
    });
  });

  group('Leftover Liso 2.0 data cleanup', () {
    test(
      'clears leftover 2.0 StoredAccount (missing PQ fields) on Liso.open',
      () async {
        final store = MemoryLocalStore();
        await store.open();
        final keyStore = InMemorySecureKeyStore();
        const accId = '0190a5b0-0000-7000-8000-000000000020';
        // Write a legacy 2.0 StoredAccount JSON (has sharing_pubkey, no PQ fields).
        await store.putMeta(
          StoredAccount.metaKey,
          jsonEncode({
            'account_id': accId,
            'device_id': '0190a5b0-0000-7000-8000-000000000021',
            'platform': 'cli',
            'personal_vault_id': '0190a5b0-0000-7000-8000-000000000022',
            'server_url': 'https://sync.example',
            'info': {
              'account_id': accId,
              'liso_id': 'AAAAAAAAAAAAAAAA',
              'identity_pubkey': 'x',
              'sharing_pubkey': 'y',
              'recovery_auth_pubkey': 'z',
              'bundle': {
                'format': 1,
                'slots': <Object>[],
                'wrapped_keyset': {
                  'v': 1,
                  'alg': 'xchacha20poly1305-ietf',
                  'kid': 'amk',
                  'nonce': 'n',
                  'ct': 'c',
                },
              },
              'bundle_version': 1,
              'is_admin': false,
              'created_at': 1,
            },
          }),
        );
        await keyStore.write('liso.device_key.$accId', cr.randomBytes(32));

        await expectLater(
          openLiso(store: store, keyStore: keyStore),
          throwsA(
            isA<LisoLegacyDataClearedException>().having(
              (e) => e.code,
              'code',
              'legacyDataCleared',
            ),
          ),
        );
        // Both store and legacy device key were cleared.
        expect(await store.getMeta(StoredAccount.metaKey), isNull);
        expect(await keyStore.read('liso.device_key.$accId'), isNull);

        // Re-opening now succeeds cleanly in noAccount state.
        final fresh = await openLiso(store: store, keyStore: keyStore);
        addTearDown(fresh.close);
        expect(fresh.state, LisoState.noAccount);
      },
    );

    test('clears local state when device keystore holds a legacy 32-byte v1 device seed', () async {
      final store = MemoryLocalStore();
      final keyStore = InMemorySecureKeyStore();
      final liso = await openLiso(store: store, keyStore: keyStore);
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw');
      final accId = liso.accountId;
      // Pretend this account is online and has a leftover 32-byte v1 device seed.
      final acc = liso.account!;
      await StoredAccount(
        accountId: acc.accountId,
        deviceId: acc.deviceId,
        info: acc.info,
        platform: acc.platform,
        personalVaultId: acc.personalVaultId,
        serverUrl: 'https://sync.example',
      ).save(store);
      await liso.close();

      await keyStore.write('liso.device_key.$accId', cr.randomBytes(32));
      final reopened = await openLiso(store: store, keyStore: keyStore);
      addTearDown(reopened.close);
      await expectLater(
        reopened.unlockWithPassword('pw'),
        throwsA(isA<LisoLegacyDataClearedException>()),
      );
      expect(reopened.state, LisoState.noAccount);
      expect(await store.getMeta(StoredAccount.metaKey), isNull);
      expect(await keyStore.read('liso.device_key.$accId'), isNull);
    });

    test(
      'clears local state when wrapped keyset is a legacy v1/v2/v3 version',
      () async {
        final store = MemoryLocalStore();
        final keyStore = InMemorySecureKeyStore();
        final liso = await openLiso(store: store, keyStore: keyStore);
        addTearDown(liso.close);
        await liso.createAccount(password: 'pw');
        final acc = liso.account!;
        final legacyKeysetBytes = Uint8List(97)..[0] = 0x03; // v3 keyset
        final wrappedLegacy = wrappedKeyToWire(
          cr.wrapKey(
            wrappingKey: liso.keys.amk,
            key: legacyKeysetBytes,
            kid: 'amk',
            slotType: cr.slotKeyset,
            scopeId: cr.uuidToBytes(acc.accountId),
          ),
        );
        acc.info = AccountInfo(
          accountId: acc.info.accountId,
          lisoId: acc.info.lisoId,
          identityPubkey: acc.info.identityPubkey,
          recoveryAuthPubkey: acc.info.recoveryAuthPubkey,
          pqSharingPubkey: acc.info.pqSharingPubkey,
          pqIdentityPubkey: acc.info.pqIdentityPubkey,
          pqRecoveryAuthPubkey: acc.info.pqRecoveryAuthPubkey,
          keyBindingSig: acc.info.keyBindingSig,
          pqKeyBindingSig: acc.info.pqKeyBindingSig,
          bundle: AccountBundle(
            slots: acc.info.bundle.slots,
            wrappedKeyset: wrappedLegacy,
          ),
          bundleVersion: acc.info.bundleVersion,
          isAdmin: acc.info.isAdmin,
          createdAt: acc.info.createdAt,
        );
        await acc.save(store);
        await liso.lock();

        await expectLater(
          liso.unlockWithPassword('pw'),
          throwsA(isA<LisoLegacyDataClearedException>()),
        );
        expect(liso.state, LisoState.noAccount);
        expect(await store.getMeta(StoredAccount.metaKey), isNull);
      },
    );
  });

  group('Pairing v2 & Emergency limits', () {
    test('decodePairingQr rejects legacy v1 QR codes', () {
      final v1Qr = jsonEncode({
        'v': 1,
        'pairing_id': 'ab' * 32,
        'eph_pub': cr.toBase64Url(Uint8List(32)),
        'server_url': 'https://sync.example',
      });
      expect(
        () => decodePairingQr(v1Qr),
        throwsA(isA<LisoSecurityException>()),
      );
    });

    test('EmergencyLimits.keysPerRequest is 100', () {
      expect(EmergencyLimits.keysPerRequest, 100);
    });
  });
}
