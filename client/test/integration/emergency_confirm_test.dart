// SPDX-License-Identifier: AGPL-3.0-only
// Emergency access against the real sync server, as the Emergency Access page drives it:
// after Confirm Contact the trusted contact shows as confirmed at once, and a dropped
// connection on the reload that follows is retried instead of replacing the list with
// "check your internet connection".
@Timeout(Duration(minutes: 5))
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:liso/core/prefs.dart';
import 'package:liso/features/emergency/emergency_screen.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../helpers.dart';
import 'sync_server.dart';

/// Fails the next `GET /v1/emergency/contacts` once when [dropNextContacts] is set, the way a
/// stale keep-alive connection does ("Connection closed before full header was received").
class _FlakyClient extends http.BaseClient {
  final _inner = http.Client();
  bool dropNextContacts = false;
  int contactsCalls = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request.method == 'GET' &&
        request.url.path == '/v1/emergency/contacts') {
      contactsCalls++;
      if (dropNextContacts) {
        dropNextContacts = false;
        throw http.ClientException(
          'Connection closed before full header was received',
          request.url,
        );
      }
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

void main() {
  final skip = SyncServer.unavailableReason();

  group('emergency access against wrangler dev', skip: skip, () {
    late SyncServer server;
    final containers = <ProviderContainer>[];

    setUpAll(() async {
      server = await SyncServer.start();
    });

    tearDownAll(() async {
      for (final c in containers) {
        c.dispose();
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await server.stop();
    });

    Future<ProviderContainer> client(String name, {http.Client? http}) async {
      final prefs = await testPrefs({
        'server_mode': ServerMode.selfHosted.name,
        'self_hosted_url': server.url.toString(),
        'auto_lock_seconds': 0,
      });
      final c = ProviderContainer(
        overrides: testOverrides(
          prefs: prefs,
          opener: (url) =>
              openTestLiso(serverUrl: url, deviceName: name, httpClient: http),
        ),
      );
      containers.add(c);
      c.listen(lisoStateProvider, (_, _) {});
      await c.read(lisoProvider.future);
      return c;
    }

    test('Confirm Contact shows the confirmed state and survives a dropped '
        'reload', () async {
      final flaky = _FlakyClient();
      final a = await client('alice', http: flaky);
      final alice = a.read(lisoProvider).requireValue;
      await alice.createAccount(
        password: testPassword,
        setupCode: server.setupCode,
      );
      final b = await client('bob');
      final bob = b.read(lisoProvider).requireValue;
      await bob.createAccount(
        password: testPassword,
        inviteCode: (await alice.createRegistrationInvite()).code,
      );

      final invited = await alice.emergency.invite(bob.lisoId);
      await bob.emergency.markVerified(alice.accountId);
      await bob.emergency.accept(invited.grantId);

      a.listen(emergencyContactsProvider, (_, _) {});
      final before = await a.read(emergencyContactsProvider.future);
      expect(before.single.status, EmergencyStatus.accepted);

      // What the Confirm Contact button does: confirm, then reload the lists.
      flaky.dropNextContacts = true;
      await a.read(emergencyContactsProvider.notifier).confirm(before.single);
      expect(
        a.read(emergencyContactsProvider).value!.single.status,
        EmergencyStatus.confirmed,
        reason: 'the card updates from the confirm response, before any reload',
      );
      final callsBefore = flaky.contactsCalls;
      a.invalidate(emergencyContactsProvider);
      expect(
        a.read(emergencyContactsProvider).value!.single.status,
        EmergencyStatus.confirmed,
        reason: 'the reload keeps showing the confirmed grant',
      );
      final after = await a.read(emergencyContactsProvider.future);
      expect(after.single.status, EmergencyStatus.confirmed);
      expect(a.read(emergencyContactsProvider).hasError, isFalse);
      expect(
        flaky.contactsCalls - callsBefore,
        2,
        reason: 'the dropped request was retried once',
      );
    });
  });

  group('helpers', () {
    test('retryOnNetworkError retries a network failure once', () async {
      var calls = 0;
      final v = await retryOnNetworkError(() async {
        calls++;
        if (calls == 1) throw const LisoNetworkException('dropped');
        return 42;
      }, delay: Duration.zero);
      expect(v, 42);
      expect(calls, 2);
    });

    test('retryOnNetworkError does not retry other errors', () async {
      var calls = 0;
      await expectLater(
        retryOnNetworkError<int>(() async {
          calls++;
          throw const LisoStateException('nope');
        }, delay: Duration.zero),
        throwsA(isA<LisoStateException>()),
      );
      expect(calls, 1);
    });
  });
}
