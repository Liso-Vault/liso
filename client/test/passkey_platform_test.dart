// SPDX-License-Identifier: AGPL-3.0-only
// The iOS/macOS passkey channel mapping and the web rp id rule (SPEC §4.6).
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/passkeys/passkey_darwin.dart';
import 'package:liso/core/passkeys/passkey_rp_id.dart';
import 'package:liso_sdk/liso_sdk.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('liso/passkeys');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  group('webRpIdFor', () {
    test('lisovault.com and its subdomains share the native rp id', () {
      expect(
        webRpIdFor('app.lisovault.com', sharedRpId: 'lisovault.com'),
        'lisovault.com',
      );
      expect(
        webRpIdFor('LisoVault.com', sharedRpId: 'lisovault.com'),
        'lisovault.com',
      );
    });
    test('any other origin uses its own host', () {
      expect(
        webRpIdFor('vault.example.org', sharedRpId: 'lisovault.com'),
        'vault.example.org',
      );
      expect(
        webRpIdFor('evillisovault.com', sharedRpId: 'lisovault.com'),
        'evillisovault.com',
      );
    });
  });

  group('DarwinPasskeyAuthenticator', () {
    final id = Uint8List.fromList(List.filled(16, 7));
    final prf = Uint8List.fromList(List.filled(32, 9));
    final salt = Uint8List.fromList(List.filled(32, 1));
    late List<MethodCall> calls;

    void answer(Object? Function(MethodCall c) f) {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        return f(c);
      });
    }

    test('create and assert map the channel results', () async {
      answer(
        (c) => switch (c.method) {
          'isAvailable' => true,
          'create' => {'credentialId': id, 'prfSupported': true},
          'assert' => {'credentialId': id, 'prfFirst': prf},
          _ => null,
        },
      );
      final a = DarwinPasskeyAuthenticator(rpId: 'lisovault.com');
      expect(await a.isAvailable, isTrue);
      final created = await a.create(
        rpId: 'lisovault.com',
        challenge: salt,
        userHandle: salt,
        userName: 'n',
        userDisplayName: 'n',
        prfSalt: salt,
        excludeCredentialIds: [id],
      );
      expect(created!.credentialId, id);
      expect(created.prfEnabled, isTrue);
      expect(created.prfOutput, isNull);
      final got = await a.assertion(
        rpId: 'lisovault.com',
        challenge: salt,
        allow: [PasskeyCredentialRequest(credentialId: id, prfSalt: salt)],
      );
      expect(got!.prfOutput, prf);
      final args = calls.last.arguments as Map;
      expect(args['rpId'], 'lisovault.com');
      expect((args['allow'] as List).single, {'id': id, 'salt': salt});
    });

    test(
      'cancelled is null; other errors throw; no plugin is unavailable',
      () async {
        answer((c) => throw PlatformException(code: 'cancelled'));
        final a = DarwinPasskeyAuthenticator(rpId: 'lisovault.com');
        expect(
          await a.assertion(
            rpId: 'lisovault.com',
            challenge: salt,
            allow: [PasskeyCredentialRequest(credentialId: id, prfSalt: salt)],
          ),
          isNull,
        );
        answer((c) => throw PlatformException(code: 'failed'));
        await expectLater(
          a.assertion(
            rpId: 'lisovault.com',
            challenge: salt,
            allow: [PasskeyCredentialRequest(credentialId: id, prfSalt: salt)],
          ),
          throwsA(isA<LisoPasskeyException>()),
        );
        messenger.setMockMethodCallHandler(channel, null);
        expect(await a.isAvailable, isFalse);
      },
    );
  });
}
