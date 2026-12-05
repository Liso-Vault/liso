// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

Uint8List _encodeVarint(int value) {
  final out = <int>[];
  var v = value;
  do {
    var b = v & 0x7f;
    v >>>= 7;
    if (v != 0) b |= 0x80;
    out.add(b);
  } while (v != 0);
  return Uint8List.fromList(out);
}

Uint8List _pbFieldBytes(int fieldNumber, List<int> data) => Uint8List.fromList([
  ..._encodeVarint((fieldNumber << 3) | 2),
  ..._encodeVarint(data.length),
  ...data,
]);

Uint8List _pbFieldVarint(int fieldNumber, int value) => Uint8List.fromList([
  ..._encodeVarint((fieldNumber << 3) | 0),
  ..._encodeVarint(value),
]);

void main() {
  group('ItemService Sprint 1 features', () {
    test(
      'duplicate clones item with fresh id and clears conflicts/history/trash',
      () async {
        final liso = await openLiso();
        addTearDown(liso.close);
        await liso.createAccount(password: 'pw-12345678');
        final v = liso.personalVaultId;

        final orig = await liso.items.create(
          vaultId: v,
          templateId: 'liso.login',
          title: 'GitHub',
          values: {'username': 'alice', 'password': 'old-password'},
          tags: ['dev'],
        );
        await liso.items.setField(v, orig.id, 'password', 'new-password');
        await liso.items.trash(v, orig.id);

        final copy = await liso.items.duplicate(v, orig.id);
        expect(copy.id, isNot(orig.id));
        expect(copy.title, 'GitHub (Copy)');
        expect(copy.trashedAt, isNull);
        expect(copy.passwordHistory, isEmpty);
        expect(copy.conflicts, isNull);
        expect(copy.tags, ['dev']);
        expect(
          fieldValue(copy.fields.firstWhere((f) => f.id == 'password')),
          'new-password',
        );
      },
    );

    test('resolveConflict handles keep mine and use theirs on scalar, field, and URL', () async {
      final liso = await openLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw-12345678');
      final v = liso.personalVaultId;

      final base = await liso.items.create(
        vaultId: v,
        templateId: 'liso.login',
        title: 'Local Title',
        values: {'username': 'local-user', 'password': 'local-password'},
        urls: [
          const ItemUrl(url: 'https://example.com', match: UrlMatch.domain),
        ],
      );
      final withConflicts = ItemRecord.fromJson({
        ...base.toJson(),
        'conflicts': [
          const RecordConflict(
            path: ['title'],
            local: 'Local Title',
            remote: 'Remote Title',
          ).toJson(),
          const RecordConflict(
            path: ['fields', 'password', 'value'],
            local: 'local-password',
            remote: 'remote-password',
          ).toJson(),
          const RecordConflict(
            path: ['urls', 'https://example.com', 'match'],
            local: 'domain',
            remote: 'exact',
          ).toJson(),
        ],
      });
      await liso.engine.put(v, withConflicts);

      // 1. Keep mine on title (index 0)
      final after1 = await liso.items.resolveConflict(
        v,
        base.id,
        0,
        useRemote: false,
      );
      expect(after1.title, 'Local Title');
      expect(after1.conflicts, hasLength(2));

      // 2. Use theirs on password (now index 0) -> records local-password in password history
      final after2 = await liso.items.resolveConflict(
        v,
        base.id,
        0,
        useRemote: true,
      );
      expect(
        fieldValue(after2.fields.firstWhere((f) => f.id == 'password')),
        'remote-password',
      );
      expect(
        after2.passwordHistory.map((h) => h.value),
        contains('local-password'),
      );
      expect(after2.conflicts, hasLength(1));

      // 3. Use theirs on URL match (now index 0) -> clears conflicts completely
      final after3 = await liso.items.resolveConflict(
        v,
        base.id,
        0,
        useRemote: true,
      );
      expect(after3.urls.single.match, UrlMatch.exact);
      expect(after3.conflicts, isNull);
    });

    test('restoreRevision restores snapshot while preserving createdAt and password history', () async {
      final liso = await openLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw-12345678');
      final v = liso.personalVaultId;

      final v1 = await liso.items.create(
        vaultId: v,
        templateId: 'liso.login',
        title: 'API Key',
        values: {'username': 'svc', 'password': 'secret-v1'},
      );
      await liso.items.setField(v, v1.id, 'password', 'secret-v2');
      final restored = await liso.items.restoreRevision(v, v1.id, v1);

      expect(restored.id, v1.id);
      expect(restored.createdAt, v1.createdAt);
      expect(
        fieldValue(restored.fields.firstWhere((f) => f.id == 'password')),
        'secret-v1',
      );
      expect(
        restored.passwordHistory.map((h) => h.value),
        contains('secret-v2'),
      );
      expect(await liso.items.revisions(v, v1.id), isEmpty);
    });
  });

  group('ContactsService (encrypted petnames)', () {
    test(
      'sets, lists, updates, persists across reopen, and removes aliases',
      () async {
        final store = MemoryLocalStore();
        final keys = InMemorySecureKeyStore();
        final liso = await openLiso(store: store, keyStore: keys);
        await liso.createAccount(password: 'pw-12345678');

        const accA = '01950000-0000-7000-8000-00000000000a';
        const accB = '01950000-0000-7000-8000-00000000000b';
        await liso.contacts.set(
          accB,
          name: 'Zoe',
          lisoId: 'LISO-ZOE1-2222-3333',
        );
        await liso.contacts.set(accA, name: 'Alice', note: 'Spouse');

        expect(liso.contacts.nameFor(accA), 'Alice');
        expect(liso.contacts.get(accA)?.note, 'Spouse');
        expect(liso.contacts.list().map((c) => c.name), ['Alice', 'Zoe']);
        await liso.close();

        // Reopen and unlock: aliases must survive encrypted in settings record.
        final liso2 = await openLiso(store: store, keyStore: keys);
        addTearDown(liso2.close);
        await liso2.unlockWithPassword('pw-12345678');
        expect(liso2.contacts.nameFor(accA), 'Alice');
        expect(liso2.contacts.get(accB)?.lisoId, 'LISO-ZOE1-2222-3333');

        await liso2.contacts.set(accA, name: '  '); // blank removes
        expect(liso2.contacts.nameFor(accA), isNull);
        expect(liso2.contacts.list().map((c) => c.name), ['Zoe']);
      },
    );
  });

  group('SshKeys (Ed25519 generation & OpenSSH PEM parsing)', () {
    test('generateEd25519 round-trips through parseOpenSshEd25519', () async {
      final liso = await openLiso();
      addTearDown(liso.close);
      final generated = SshKeys.generateEd25519(comment: 'alice@liso');

      expect(generated.keyType, 'ed25519');
      expect(
        generated.privateKey,
        startsWith('-----BEGIN OPENSSH PRIVATE KEY-----'),
      );
      expect(
        generated.privateKey.trim(),
        endsWith('-----END OPENSSH PRIVATE KEY-----'),
      );
      expect(generated.publicKey, startsWith('ssh-ed25519 '));
      expect(generated.publicKey, endsWith(' alice@liso'));
      expect(generated.fingerprint, startsWith('SHA256:'));
      expect(generated.comment, 'alice@liso');

      final parsed = SshKeys.parseOpenSshEd25519(generated.privateKey);
      expect(parsed.publicKey, generated.publicKey);
      expect(parsed.fingerprint, generated.fingerprint);
      expect(parsed.comment, 'alice@liso');
    });

    test(
      'strips newlines from comments to prevent authorized_keys injection',
      () async {
        await openLiso().then((l) => l.close());
        final generated = SshKeys.generateEd25519(
          comment: 'alice\nssh-ed25519 EVIL evil@host',
        );
        expect(generated.publicKey, isNot(contains('\n')));
        expect(generated.publicKey, isNot(contains('\r')));
      },
    );

    test('parseOpenSshEd25519 rejects malformed input', () {
      expect(
        () => SshKeys.parseOpenSshEd25519('not a pem'),
        throwsFormatException,
      );
      expect(
        () => SshKeys.parseOpenSshEd25519(
          '-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----',
        ),
        throwsFormatException,
      );
    });
  });

  group('Otp Sprint 1 features (nextTotp & Google Authenticator migration)', () {
    test('nextTotp matches totp one period ahead', () {
      const v = TotpValue(
        secret: 'JBSWY3DPEHPK3PXP',
        algorithm: OtpAlgorithm.sha1,
        digits: 6,
        period: 30,
      );
      final nowMs = DateTime.utc(2026, 1, 1, 0, 0, 27).millisecondsSinceEpoch;
      final next = Otp.nextTotp(v, atMs: nowMs);
      final future = Otp.totp(v, atMs: nowMs + 30000);
      expect(next, future);
    });

    test('parseMigrationUri decodes TOTP and HOTP entries from protobuf payload', () {
      final secret1 = utf8.encode('12345678901234567890');
      final secret2 = utf8.encode('ABCDEFGHIJ');

      final entry1 = Uint8List.fromList([
        ..._pbFieldBytes(1, secret1),
        ..._pbFieldBytes(2, utf8.encode('GitHub:alice@example.com')),
        ..._pbFieldBytes(3, utf8.encode('GitHub')),
        ..._pbFieldVarint(4, 1), // SHA1
        ..._pbFieldVarint(5, 1), // 6 digits
        ..._pbFieldVarint(6, 2), // TOTP
      ]);
      final entry2 = Uint8List.fromList([
        ..._pbFieldBytes(1, secret2),
        ..._pbFieldBytes(2, utf8.encode('HardwareToken')),
        ..._pbFieldBytes(3, utf8.encode('Acme')),
        ..._pbFieldVarint(4, 2), // SHA256
        ..._pbFieldVarint(5, 2), // 8 digits
        ..._pbFieldVarint(6, 1), // HOTP
        ..._pbFieldVarint(7, 42), // counter
      ]);
      final payload = Uint8List.fromList([
        ..._pbFieldBytes(1, entry1),
        ..._pbFieldBytes(1, entry2),
        ..._pbFieldVarint(2, 1), // version
      ]);
      final uri =
          'otpauth-migration://offline?data=${Uri.encodeQueryComponent(base64Encode(payload))}';

      final parsed = Otp.parseMigrationUri(uri);
      expect(parsed, hasLength(2));

      expect(parsed[0].isTotp, isTrue);
      expect(parsed[0].issuer, 'GitHub');
      expect(parsed[0].label, 'alice@example.com');
      expect(parsed[0].totp!.digits, 6);
      expect(parsed[0].totp!.algorithm, OtpAlgorithm.sha1);
      expect(base32Decode(parsed[0].totp!.secret), secret1);

      expect(parsed[1].isTotp, isFalse);
      expect(parsed[1].issuer, 'Acme');
      expect(parsed[1].label, 'HardwareToken');
      expect(parsed[1].hotp!.digits, 8);
      expect(parsed[1].hotp!.algorithm, OtpAlgorithm.sha256);
      expect(parsed[1].hotp!.counter, 42);
      expect(base32Decode(parsed[1].hotp!.secret), secret2);
    });

    test('parseMigrationUri rejects invalid URIs', () {
      expect(
        () => Otp.parseMigrationUri('otpauth://totp/x?secret=AAAA'),
        throwsA(isA<LisoSdkException>()),
      );
      expect(
        () => Otp.parseMigrationUri('otpauth-migration://offline'),
        throwsA(isA<LisoSdkException>()),
      );
      expect(
        () => Otp.parseMigrationUri('otpauth-migration://offline?data='),
        throwsA(isA<LisoSdkException>()),
      );
    });
  });

  group('Liso.verifyRecoveryPhrase', () {
    test(
      'returns true for the real recovery phrase and false for wrong phrases',
      () async {
        final liso = await openLiso();
        addTearDown(liso.close);
        final phrase = await liso.createAccount(password: 'pw-12345678');

        expect(await liso.verifyRecoveryPhrase(phrase), isTrue);
        expect(
          await liso.verifyRecoveryPhrase('abandon ' * 11 + 'about'),
          isFalse,
        );
        expect(await liso.verifyRecoveryPhrase('not a valid phrase'), isFalse);
      },
    );
  });
}
