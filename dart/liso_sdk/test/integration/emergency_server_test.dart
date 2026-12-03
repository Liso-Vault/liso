// SPDX-License-Identifier: Apache-2.0
@Timeout(Duration(minutes: 6))
library;

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import '../support.dart';
import 'server_harness.dart';

void main() {
  final skip = SyncServerHarness.unavailableReason();
  if (skip != null) {
    // ignore: avoid_print
    print('Skipping emergency access integration tests: $skip');
  }

  group('emergency access against the real sync server', skip: skip, () {
    late SyncServerHarness server;
    final open = <Liso>[];

    setUpAll(() async {
      server = await SyncServerHarness.start();
    });

    tearDownAll(() async {
      for (final l in open) {
        await l.close();
      }
      await server.stop();
    });

    Matcher apiError(ErrorCode code) =>
        throwsA(isA<LisoApiException>().having((e) => e.code, 'code', code));

    test('invite, confirm, request, approve, open read-only, sync keys, '
        'rotate and revoke', () async {
      final alice = await openLiso(serverUrl: server.url, deviceName: 'alice');
      open.add(alice);
      await alice.createAccount(
        password: 'alice pw',
        setupCode: server.setupCode,
      );
      final bob = await openLiso(serverUrl: server.url, deviceName: 'bob');
      open.add(bob);
      await bob.createAccount(
        password: 'bob pw',
        inviteCode: (await alice.createRegistrationInvite()).code,
      );

      await alice.items.create(
        templateId: 'liso.login',
        title: 'Mail',
        values: {'username': 'alice', 'password': 'mail-pw-1'},
      );
      final family = await alice.sharing.createSharedVault('Family');
      await alice.items.create(
        vaultId: family,
        templateId: 'liso.login',
        title: 'Netflix',
        values: {'password': 'family-pw'},
      );
      await alice.syncNow();

      // Grantor names bob by Liso ID (which proves his key).
      final invited = await alice.emergency.invite(bob.lisoId, waitDays: 3);
      expect(invited.status, EmergencyStatus.invited);
      expect(invited.waitDays, 3);
      await expectLater(
        () => alice.emergency.invite(bob.lisoId),
        apiError(ErrorCode.conflict),
      );

      // Contact accepts after comparing the Safety Number.
      final mine = await bob.emergency.granted();
      expect(mine.single.grantorAccountId, alice.accountId);
      expect(
        await bob.emergency.safetyNumber(alice.accountId),
        await alice.emergency.safetyNumber(bob.accountId),
      );
      await bob.emergency.markVerified(alice.accountId);
      await bob.emergency.accept(invited.grantId);

      // Grantor confirms: every key of every owned vault is sealed to bob.
      final accepted = (await alice.emergency.contacts()).single;
      expect(accepted.status, EmergencyStatus.accepted);
      final confirmed = await alice.emergency.confirm(accepted);
      expect(confirmed.status, EmergencyStatus.confirmed);
      expect(confirmed.keys!.map((k) => k.vaultId).toSet(), {
        alice.personalVaultId,
        family,
      });
      expect(await alice.emergency.syncKeys(), 0); // nothing missing

      // Nothing is readable before a request is approved.
      await expectLater(
        () => bob.emergency.open(confirmed),
        apiError(ErrorCode.forbidden),
      );
      final requested = await bob.emergency.request(confirmed.grantId);
      expect(requested.status, EmergencyStatus.recoveryRequested);
      expect(requested.releaseAt, requested.requestedAt! + 3 * 86400000);
      expect(
        (await alice.emergency.contacts()).single.status,
        EmergencyStatus.recoveryRequested,
      );
      await expectLater(
        () => bob.emergency.open(requested),
        apiError(ErrorCode.forbidden),
      );

      // Early approval releases the keys.
      final approved = await alice.emergency.approve(requested.grantId);
      expect(approved.status, EmergencyStatus.recoveryApproved);
      final snap = await bob.emergency.open(approved);
      expect(snap.grantor.accountId, alice.accountId);
      final titles = {
        for (final v in snap.vaults)
          for (final i in v.items) i.title,
      };
      expect(titles, containsAll(['Mail', 'Netflix']));
      expect(snap.vaults.firstWhere((v) => v.vaultId == family).name, 'Family');
      expect(snap.vaults.every((v) => v.unreadable == 0), isTrue);
      // Bob's own vaults are untouched: the snapshot never enters his engine.
      expect(bob.engine.vaultOrNull(family), isNull);

      // Export: an encrypted .liso of the grantor's data that round-trips.
      final bytes = await bob.exports.encryptBundleAsync(
        snap.toExportBundle(),
        'export passphrase',
      );
      final back = await ExportService.readEncryptedAsync(
        bytes,
        'export passphrase',
        isolate: false,
      );
      expect(back.vaults, hasLength(2));

      // A vault created later is covered once the grantor's client syncs keys.
      final later = await alice.sharing.createSharedVault('Later');
      await alice.syncNow();
      expect(await alice.emergency.syncKeys(), 1);
      expect((await bob.emergency.open(approved)).vaults, hasLength(3));

      // After access was used: rotate every owned vault, still readable for alice.
      expect(await alice.emergency.rotateOwnedVaults(), isEmpty);
      expect(alice.engine.vault(alice.personalVaultId).currentEpoch, 2);
      await alice.lock();
      await alice.unlockWithPassword('alice pw');
      expect(
        alice.items
            .list(vaultId: alice.personalVaultId)
            .map((i) => i.item.title)
            .contains('Mail'),
        isTrue,
      );
      // The still-active grant picks up the new epochs.
      expect(await alice.emergency.syncKeys(), 3);
      expect(later, isNotEmpty);

      // Reject closes access; revoke deletes the grant.
      await alice.emergency.reject(approved.grantId);
      await expectLater(
        () => bob.emergency.open(approved),
        apiError(ErrorCode.forbidden),
      );
      await alice.emergency.revoke(approved.grantId);
      expect(await bob.emergency.granted(), isEmpty);
      await expectLater(
        () => bob.emergency.open(approved),
        apiError(ErrorCode.notFound),
      );
    });
  });
}
