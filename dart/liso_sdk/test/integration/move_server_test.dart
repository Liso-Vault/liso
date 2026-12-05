// SPDX-License-Identifier: Apache-2.0
@Timeout(Duration(minutes: 8))
library;

import 'dart:typed_data';

import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import '../support.dart';
import 'server_harness.dart';

/// Moving an account between two real servers: a self-hosted source (owner registration)
/// and a target with open registration standing in for Liso Cloud.
void main() {
  final skip = SyncServerHarness.unavailableReason();

  group('move to another server (wrangler dev)', skip: skip, () {
    late SyncServerHarness source;
    late SyncServerHarness target;
    final opened = <Liso>[];

    Future<Liso> open(Uri url, String name) async {
      final l = await openLiso(serverUrl: url, deviceName: name);
      opened.add(l);
      return l;
    }

    setUpAll(() async {
      source = await SyncServerHarness.start();
      target = await SyncServerHarness.start(
        vars: {'REGISTRATION_MODE': 'open'},
      );
    });

    tearDownAll(() async {
      for (final l in opened) {
        await l.close();
      }
      await source.stop();
      await target.stop();
    });

    test(
      'moves a self-hosted account, its files and its other device',
      () async {
        final d1 = await open(source.url, 'mover');
        final phrase = await d1.createAccount(
          password: 'pw',
          setupCode: source.setupCode,
        );
        final login = await d1.items.create(
          templateId: 'liso.login',
          title: 'Bank',
          values: {'username': 'me', 'password': 'secret-1'},
        );
        final shared = await d1.sharing.createSharedVault('Family');
        await d1.items.create(
          vaultId: shared,
          templateId: 'liso.wifi',
          title: 'Wifi',
        );
        final bytes = Uint8List.fromList(
          List.generate(9 * 1024 * 1024 + 77, (i) => (i * 13) & 0xff),
        );
        final file = await d1.files.upload(
          d1.personalVaultId,
          bytes,
          name: 'scan.pdf',
        );
        await d1.syncNow();

        final d2 = await open(source.url, 'follower');
        await d2.recoveryLogin(recoveryPhrase: phrase);
        await eventually(
          () => d2.items.get(d2.personalVaultId, login.id) != null,
        );

        final inv = await d1.moves.inventory();
        expect(inv.sourceReachable, isTrue);
        expect(inv.items, greaterThanOrEqualTo(2));
        expect(inv.files, 1);
        expect(inv.otherDevices, 1);
        expect(inv.vaults.length, 2);

        await expectLater(
          d1.moves.moveTo(
            target.url,
            recoveryPhrase: Liso.generateRecoveryPhrase(),
          ),
          throwsA(
            isA<MoveException>().having(
              (e) => e.failure,
              'failure',
              MoveFailure.wrongPhrase,
            ),
          ),
        );

        final stages = <MoveStage>{};
        final sub = d1.moves.progress.listen((p) => stages.add(p.stage));
        await d1.moves.moveTo(target.url, recoveryPhrase: phrase);
        await Future<void>.delayed(Duration.zero);
        await sub.cancel();
        expect(
          stages,
          containsAll([MoveStage.register, MoveStage.records, MoveStage.done]),
        );

        // This device is on the target, still unlocked, with the same identity.
        expect(d1.account!.serverUrl, target.url.toString());
        expect(d1.isUnlocked, isTrue);
        await d1.syncNow();
        expect(d1.items.get(d1.personalVaultId, login.id)!.title, 'Bank');
        expect(
          d1.items.list(vaultId: shared).map((i) => i.item.title),
          contains('Wifi'),
        );
        expect(await d1.files.download(d1.personalVaultId, file.fileId), bytes);
        expect((await d1.moves.state())!.isDone, isTrue);

        // The old server froze the account (Phase 2 server).
        final frozen = await d2.moves.fetchServerNotice();
        expect(frozen?.toServer, target.url.toString());

        // The other device sees the encrypted notice and follows with one call. An edit it
        // makes before switching (old token: the old server may still take it, or refuse it
        // and leave it unsent) is carried over.
        await d2.syncNow();
        final late = await d2.items.create(
          templateId: 'liso.login',
          title: 'Late edit',
          values: {'password': 'made-after-the-move'},
        );
        try {
          await d2.syncNow();
        } on Object {
          // refused by the frozen server: stays unsent
        }
        final n = await d2.moves.knownNotice();
        expect(n, isNotNull);
        expect(n!.toServer, target.url.toString());
        await d2.moves.follow(n);
        expect(d2.account!.serverUrl, target.url.toString());
        expect(d2.items.get(d2.personalVaultId, login.id)!.title, 'Bank');
        expect(await d2.moves.knownNotice(), isNull);
        await d2.syncNow();
        await d1.syncNow();
        expect(d1.items.get(d1.personalVaultId, late.id)?.title, 'Late edit');

        // Edits flow between the two devices on the target.
        await d2.items.setField(
          d2.personalVaultId,
          login.id,
          'password',
          'secret-2',
        );
        await d2.syncNow();
        await d1.syncNow();
        expect(
          fieldValue(
            d1.items
                .get(d1.personalVaultId, login.id)!
                .fields
                .firstWhere((f) => f.id == 'password'),
          ),
          'secret-2',
        );
        final devices = await d1.moves.targetDevices();
        expect(
          devices.map((d) => d.deviceId),
          containsAll([d1.deviceId, d2.deviceId]),
        );

        // Removing the old copy deletes the account on the old server only.
        expect(await d1.moves.devicesLeftBehind(), isEmpty);
        await d1.moves.removeOldCopy(deleteOwnedSharedVaults: true);
        expect(await d1.moves.state(), isNull);
        await d1.syncNow();
        expect(d1.items.get(d1.personalVaultId, login.id), isNotNull);
      },
    );

    test(
      'moves a This Device Only account and resumes after a cancel',
      () async {
        final l = await open(target.url, 'local');
        // A local-only account: open without a server.
        final local = await openLiso(deviceName: 'local');
        opened.add(local);
        final phrase = await local.createAccount(password: 'pw');
        final item = await local.items.create(
          templateId: 'liso.login',
          title: 'Router',
          values: {'password': 'admin'},
        );
        final inv = await local.moves.inventory();
        expect(inv.localOnly, isTrue);
        expect(inv.items, 1);

        // A cancelled move leaves the device untouched and removes the target copy.
        final cancel = MoveCancelToken()..cancel();
        await expectLater(
          local.moves.moveTo(
            target.url,
            recoveryPhrase: phrase,
            cancel: cancel,
          ),
          throwsA(isA<MoveException>()),
        );
        expect(local.isLocalOnly, isTrue);
        await local.moves.cancel();
        expect(await local.moves.state(), isNull);

        await local.moves.moveTo(target.url, recoveryPhrase: phrase);
        expect(local.isLocalOnly, isFalse);
        expect(
          local.items.get(local.personalVaultId, item.id)!.title,
          'Router',
        );

        // A fresh device can sign in on the target with the same phrase.
        await l.recoveryLogin(recoveryPhrase: phrase);
        await eventually(() => l.items.get(l.personalVaultId, item.id) != null);
        expect(l.lisoId, local.lisoId);
      },
    );
  });
}
