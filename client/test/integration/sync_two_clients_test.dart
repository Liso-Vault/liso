// SPDX-License-Identifier: AGPL-3.0-only
// Two app clients (provider containers, as the UI uses them) against the real sync server:
// create with the setup code, restore with the recovery phrase, realtime push both ways,
// offline queue flushed on reconnect, and lock/unlock on a synced device.
@Timeout(Duration(minutes: 5))
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/prefs.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/state/vault_repository.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../helpers.dart';
import 'sync_server.dart';

void main() {
  final skip = SyncServer.unavailableReason();

  group('two clients against wrangler dev', skip: skip, () {
    late SyncServer server;
    late ProviderContainer a;
    late ProviderContainer b;

    setUpAll(() async {
      server = await SyncServer.start();
    });

    tearDownAll(() async {
      a.dispose();
      b.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await server.stop();
    });

    Future<ProviderContainer> client(String name) async {
      final prefs = await testPrefs({
        'server_mode': ServerMode.selfHosted.name,
        'self_hosted_url': server.url.toString(),
        'auto_lock_seconds': 0,
      });
      final c = ProviderContainer(
        overrides: testOverrides(
          prefs: prefs,
          opener: (url) => openTestLiso(serverUrl: url, deviceName: name),
        ),
      );
      c.listen(lisoStateProvider, (_, _) {});
      c.listen(vaultRepositoryProvider, (_, _) {});
      c.listen(itemsProvider(const ItemFilter()), (_, _) {});
      c.listen(syncStatusProvider, (_, _) {});
      await c.read(lisoProvider.future);
      return c;
    }

    List<String> titles(ProviderContainer c) => [
      for (final v in c.read(itemsProvider(const ItemFilter()))) v.item.title,
    ];

    Liso lisoOf(ProviderContainer c) => c.read(lisoProvider).requireValue;

    test(
      'create, restore, realtime both ways, offline queue, lock and unlock',
      () async {
        expect(
          server.setupCode,
          isNotNull,
          reason: 'SETUP_CODE missing in server/sync/.dev.vars',
        );
        a = await client('client-a');
        final la = lisoOf(a);
        expect(la.isLocalOnly, isFalse);
        final phrase = await la.createAccount(
          password: testPassword,
          setupCode: server.setupCode,
        );
        final repoA = a.read(vaultRepositoryProvider)!;
        await repoA.save(
          la.personalVaultId,
          repoA.newItem('liso.login', title: 'From A'),
        );
        await la.syncNow();

        b = await client('client-b');
        final lb = lisoOf(b);
        await lb.recoveryLogin(recoveryPhrase: phrase);
        expect(lb.accountId, la.accountId);
        await eventually(
          () => titles(b).contains('From A'),
          reason: 'initial sync on B',
        );

        await eventually(
          () =>
              la.sync?.socket?.status == AccountSocketStatus.connected &&
              lb.sync?.socket?.status == AccountSocketStatus.connected,
          reason: 'both sockets connected',
        );
        expect(
          b.read(syncStatusProvider).socket,
          AccountSocketStatus.connected,
        );

        final repoB = b.read(vaultRepositoryProvider)!;
        await repoB.save(
          lb.personalVaultId,
          repoB.newItem('liso.secure-note', title: 'From B'),
        );
        await eventually(
          () => titles(a).contains('From B'),
          reason: 'realtime push B -> A',
        );
        await repoA.save(
          la.personalVaultId,
          repoA.newItem('liso.secure-note', title: 'Realtime A'),
        );
        await eventually(
          () => titles(b).contains('Realtime A'),
          reason: 'realtime push A -> B',
        );

        // Offline queue: B goes offline, edits locally, then reconnects and flushes.
        await lb.sync!.stop();
        final offline = await repoB.save(
          lb.personalVaultId,
          repoB.newItem('liso.secure-note', title: 'Offline B'),
        );
        expect(lb.engine.get(lb.personalVaultId, offline.id)!.dirty, isTrue);
        expect(titles(a), isNot(contains('Offline B')));
        await lb.sync!.start();
        await eventually(
          () => titles(a).contains('Offline B'),
          reason: 'offline queue flushed',
        );
        expect(lb.engine.get(lb.personalVaultId, offline.id)!.dirty, isFalse);

        // Lock and unlock a synced device; data and sync come back.
        await la.lock();
        await pumpEventQueue();
        expect(a.read(lisoStateProvider), LisoState.locked);
        await la.unlockWithPassword(testPassword);
        await pumpEventQueue();
        expect(a.read(lisoStateProvider), LisoState.unlocked);
        expect(
          titles(a),
          containsAll(['From A', 'From B', 'Realtime A', 'Offline B']),
        );
        await eventually(
          () => la.sync?.socket?.status == AccountSocketStatus.connected,
          reason: 'A reconnects',
        );
      },
    );
  });
}
