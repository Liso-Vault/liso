// SPDX-License-Identifier: Apache-2.0
@Timeout(Duration(minutes: 6))
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import '../support.dart';
import 'server_harness.dart';

void main() {
  final skip = SyncServerHarness.unavailableReason();
  if (skip != null) {
    // ignore: avoid_print
    print('Skipping sync server integration tests: $skip');
  }

  group('against the real sync server (wrangler dev)', skip: skip, () {
    late SyncServerHarness server;
    late Liso a1; // alice, device 1
    late Liso a2; // alice, device 2 (recovery login)
    late Liso a3; // alice, device 3 (QR pairing)
    late Liso b1; // bob
    late String alicePhrase;
    late String sharedVaultId;
    late String fileId;
    final fileData = Uint8List.fromList(
      List.generate(9 * 1024 * 1024 + 12345, (i) => (i * 31 + 7) & 0xff),
    );

    setUpAll(() async {
      server = await SyncServerHarness.start();
    });

    tearDownAll(() async {
      for (final l in [
        if (_open.contains('a1')) a1,
        if (_open.contains('a2')) a2,
        if (_open.contains('a3')) a3,
        if (_open.contains('b1')) b1,
      ]) {
        await l.close();
      }
      if (Platform.environment['LISO_IT_LOG'] == '1') {
        // ignore: avoid_print
        print(server.recentLog);
      }
      await server.stop();
    });

    test('meta and capabilities', () async {
      final l = await openLiso(serverUrl: server.url);
      final m = await l.serverMeta();
      expect(m.capabilities.files, isTrue);
      expect(m.capabilities.registrationMode, RegistrationMode.owner);
      final e = await l.entitlements();
      expect(e.files, isTrue);
      await l.close();
    });

    test('create account with the setup code', () async {
      expect(
        server.setupCode,
        isNotNull,
        reason: 'SETUP_CODE missing in .dev.vars',
      );
      a1 = await openLiso(serverUrl: server.url, deviceName: 'alice-1');
      _open.add('a1');
      final bad = await openLiso(serverUrl: server.url);
      await expectLater(
        bad.createAccount(password: 'pw', setupCode: 'wrong-code'),
        throwsA(
          isA<LisoApiException>().having(
            (e) => e.code,
            'code',
            ErrorCode.invalidSetupCode,
          ),
        ),
      );
      await bad.close();
      alicePhrase = await a1.createAccount(
        password: 'alice pw',
        setupCode: server.setupCode,
      );
      expect(a1.account!.info.isAdmin, isTrue);
      await a1.items.create(
        templateId: 'liso.login',
        title: 'Mail',
        values: {'username': 'alice', 'password': 'mail-pw-1'},
      );
      await a1.syncNow();
      expect(
        a1.engine.records(a1.personalVaultId).every((r) => !r.dirty),
        isTrue,
      );
    });

    test('second device via recovery phrase sees the data', () async {
      a2 = await openLiso(serverUrl: server.url, deviceName: 'alice-2');
      _open.add('a2');
      final wrong = await openLiso(serverUrl: server.url);
      await expectLater(
        wrong.recoveryLogin(recoveryPhrase: Liso.generateRecoveryPhrase()),
        throwsA(isA<LisoAuthException>()),
      );
      await wrong.close();
      await a2.recoveryLogin(recoveryPhrase: alicePhrase);
      expect(a2.accountId, a1.accountId);
      expect(a2.personalVaultId, a1.personalVaultId);
      await eventually(
        () => a2.items.list().any((i) => i.item.title == 'Mail'),
        reason: 'initial sync on device 2',
      );
      // password unlock works on the new device too
      await a2.lock();
      await a2.unlockWithPassword('alice pw');
      await eventually(
        () => a2.sync?.socket?.status == AccountSocketStatus.connected,
        reason: 'device 2 socket',
      );
    });

    test('realtime propagation over the account socket', () async {
      await eventually(
        () => a1.sync?.socket?.status == AccountSocketStatus.connected,
        reason: 'device 1 socket',
      );
      final item = await a1.items.create(
        templateId: 'liso.secure-note',
        title: 'Realtime note',
      );
      await eventually(
        () => a2.items.get(a2.personalVaultId, item.id) != null,
        reason: 'socket push to device 2',
      );
    });

    test('offline edits on both devices merge three ways', () async {
      final v = a1.personalVaultId;
      final mail = a1.items
          .list()
          .firstWhere((i) => i.item.title == 'Mail')
          .item;
      await eventually(() => a2.items.get(v, mail.id) != null);
      await a1.sync!.stop();
      await a2.sync!.stop();

      // device 1: title + password; device 2: username + password (same field → conflict)
      await a1.items.save(
        v,
        patchItem(a1.items.get(v, mail.id)!, {'title': 'Mail (work)'}),
      );
      await a1.items.setField(v, mail.id, 'password', 'from-device-1');
      await a2.items.setField(v, mail.id, 'username', 'alice@work');
      await a2.items.setField(v, mail.id, 'password', 'from-device-2');
      expect(a1.engine.get(v, mail.id)!.dirty, isTrue);
      expect(a2.engine.get(v, mail.id)!.dirty, isTrue);

      await a1.syncNow(); // applied
      final merged = <SyncEvent>[];
      final sub = a2.syncEvents.listen(merged.add);
      await a2.syncNow(); // conflict → merge → applied
      await sub.cancel();
      expect(merged.whereType<SyncRecordMerged>(), isNotEmpty);
      await a1.syncNow();

      for (final l in [a1, a2]) {
        final i = l.items.get(v, mail.id)!;
        expect(i.title, 'Mail (work)');
        expect(
          fieldValue(i.fields.firstWhere((f) => f.id == 'username')),
          'alice@work',
        );
        expect(i.conflicts, isNotNull);
        expect(i.conflicts!.any((c) => c.path.contains('password')), isTrue);
        expect(l.engine.get(v, mail.id)!.dirty, isFalse);
      }
      expect(a1.engine.get(v, mail.id)!.rev, a2.engine.get(v, mail.id)!.rev);

      // deleting on one side while the other edits: the edit wins (resurrect)
      final note = await a1.items.create(
        templateId: 'liso.secure-note',
        title: 'to delete',
      );
      await a1.syncNow();
      await a2.syncNow();
      await a1.items.deletePermanently(v, note.id);
      await a2.items.save(
        v,
        patchItem(a2.items.get(v, note.id)!, {'title': 'edited'}),
      );
      await a1.syncNow();
      await a2.syncNow();
      await a1.syncNow();
      expect(a1.items.get(v, note.id)?.title, 'edited');

      await a1.sync!.start();
      await a2.sync!.start();
      await eventually(
        () =>
            a1.sync!.socket!.status == AccountSocketStatus.connected &&
            a2.sync!.socket!.status == AccountSocketStatus.connected,
      );
    });

    test('QR pairing enrolls a third device', () async {
      a3 = await openLiso(
        serverUrl: server.url,
        platform: DevicePlatform.macos,
        deviceName: 'alice-3',
      );
      _open.add('a3');
      final s = await a3.startPairing();
      final qr = decodePairingQr(s.qrText);
      expect(qr.pairingId, s.qr.pairingId);
      final approver = await a1.approvePairing(qr);
      final peer = await approver.peer;
      expect(peer.platform, DevicePlatform.macos);
      expect(peer.deviceName, 'alice-3');
      final wrong = approver.code == '000000' ? '111111' : '000000';
      expect(await s.submitCode(wrong), isFalse);
      expect(s.attemptsLeft, 2);
      expect(await s.submitCode(approver.code), isTrue);
      await Future.wait([s.done, approver.done]);
      expect(a3.isUnlocked, isTrue);
      expect(a3.accountId, a1.accountId);
      expect(a3.personalVaultId, a1.personalVaultId);
      await eventually(
        () => a3.items.list().any((i) => i.item.title == 'Mail (work)'),
        reason: 'device 3 sync',
      );
      final devices = await a1.devices.list();
      expect(devices.where((d) => !d.revoked), hasLength(3));
      expect(devices.every((d) => d.verified), isTrue);
      expect(devices.every((d) => d.pqVerified), isTrue);
      expect(
        devices.firstWhere((d) => d.isThisDevice).online,
        isTrue,
        reason: 'device 1 has its socket open',
      );

      // Device 3 reports its details; device 1 reads them from the encrypted vault.
      expect(
        await a3.devices.publishDetails(
          const DeviceDetails(
            model: 'MacBook Pro',
            os: 'macOS',
            osVersion: '15.2',
          ),
        ),
        isTrue,
      );
      await a3.syncNow();
      await eventually(
        () => a1.devices.detailsOf(a3.deviceId)?.model == 'MacBook Pro',
        reason: 'device details on device 1',
      );
      final d3 = (await a1.devices.list()).firstWhere(
        (d) => d.info.deviceId == a3.deviceId,
      );
      expect(d3.details?.addedVia, DeviceAddedVia.pairing);
      expect(d3.details?.osLabel, 'macOS 15.2');
    });

    test('pairing code proof is bound to the transcript', () async {
      final t = PairingCodeTranscript(
        pairingId: '0190a5b0-0000-7000-8000-000000000000',
        kem: KemAlgorithm.xwing,
        ephPubHash: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        platform: DevicePlatform.ios,
      );
      expect(pairingCodeMac('123456', t), isNot(pairingCodeMac('123457', t)));
      expect(newPairingCode(), matches(RegExp(r'^\d{6}$')));
    });

    test(
      'file upload in 8 MiB parts and range download on another device',
      () async {
        final v = a1.personalVaultId;
        var progress = 0;
        final m = await a1.files.upload(
          v,
          fileData,
          name: 'big.bin',
          onProgress: (sent, _) => progress = sent,
        );
        fileId = m.fileId;
        expect(progress, greaterThan(FileService.partBytes));
        await a1.syncNow();
        await eventually(
          () => a3.files.manifest(v, fileId) != null,
          reason: 'manifest on device 3',
        );
        final whole = await a3.files.download(v, fileId);
        expect(whole.length, fileData.length);
        expect(whole, fileData);
        await a3.store.deleteFileBlob(v, fileId); // force Range requests
        final part = await a3.files.downloadRange(
          v,
          fileId,
          8 * 1024 * 1024 - 10,
          100000,
        );
        expect(
          part,
          fileData.sublist(8 * 1024 * 1024 - 10, 8 * 1024 * 1024 - 10 + 100000),
        );
      },
    );

    test('revoking a device wipes it over the socket', () async {
      final states = <LisoState>[];
      final sub = a2.stateChanges.listen(states.add);
      final revokedId = a2.deviceId;
      await a1.devices.revoke(revokedId);
      await eventually(
        () => a2.state == LisoState.noAccount,
        reason: 'device 2 wiped',
      );
      await sub.cancel();
      expect(await a2.store.vaults(), isEmpty);
      final devices = await a1.devices.list();
      expect(
        devices.firstWhere((d) => d.info.deviceId == revokedId).revoked,
        isTrue,
      );
    });

    test(
      'shared vault: invite, Safety Number, accept, edit, remove + rotation',
      () async {
        final invite = await a1.createRegistrationInvite();
        b1 = await openLiso(serverUrl: server.url, deviceName: 'bob-1');
        _open.add('b1');
        await b1.createAccount(password: 'bob pw', inviteCode: invite.code);
        expect(b1.account!.info.isAdmin, isFalse);

        sharedVaultId = await a1.sharing.createSharedVault('Family');
        final shared = await a1.items.create(
          vaultId: sharedVaultId,
          templateId: 'liso.login',
          title: 'Netflix',
          values: {'password': 'family-pw'},
        );
        await a1.syncNow();
        await a1.sharing.invite(sharedVaultId, b1.lisoId);

        final pending = await b1.sharing.pendingInvites();
        expect(pending, hasLength(1));
        final inv = pending.single;
        expect(inv.inviter.accountId, a1.accountId);
        expect(inv.safetyNumber, await a1.sharing.safetyNumber(b1.accountId));
        expect(inv.invite.role, VaultRole.editor);

        await b1.sharing.acceptInvite(inv);
        await eventually(
          () => b1.items.get(sharedVaultId, shared.id) != null,
          reason: 'shared item on bob',
        );
        expect(b1.sharing.vaultName(sharedVaultId), 'Family');

        await b1.items.setField(sharedVaultId, shared.id, 'username', 'bob');
        await b1.syncNow();
        await eventually(() {
          final i = a1.items.get(sharedVaultId, shared.id);
          return i != null &&
              fieldValue(i.fields.firstWhere((f) => f.id == 'username')) ==
                  'bob';
        }, reason: 'bob edit on alice');

        final members = await a1.sharing.members(sharedVaultId);
        expect(
          members.members.where((m) => m.status == MemberStatus.active),
          hasLength(2),
        );

        await a1.sharing.removeMember(sharedVaultId, b1.accountId);
        expect(a1.engine.vault(sharedVaultId).currentEpoch, 2);
        await eventually(
          () => b1.engine.vaultOrNull(sharedVaultId) == null,
          reason: 'vault removed on bob',
        );
        await eventually(
          () =>
              a1.engine.records(sharedVaultId).every((r) => !r.dirty) &&
              a1.engine.records(sharedVaultId).isNotEmpty,
        );
        // background re-encryption moved every record to epoch 2
        await a1.sharing.reencryptInBackground(sharedVaultId);
        await a1.syncNow();
        final fresh = await a1.store.records(sharedVaultId);
        expect(
          fresh.where((r) => !r.isDeleted).every((r) => r.keyEpoch == 2),
          isTrue,
        );
        // device 3 (same account) follows the rotation
        await eventually(
          () => a3.engine.vaultOrNull(sharedVaultId)?.currentEpoch == 2,
          reason: 'rotation on device 3',
        );
        await a3.syncNow();
        expect(a3.items.get(sharedVaultId, shared.id)?.title, 'Netflix');
      },
    );

    test('password change propagates; recovery rotation; deletion', () async {
      await a1.changePassword('alice pw 2');
      await eventually(
        () => a3.account!.info.bundleVersion == a1.account!.info.bundleVersion,
        reason: 'account_updated on device 3',
      );
      expect(await a3.verifyPassword('alice pw 2'), isTrue);

      final newPhrase = await a1.rotateRecoveryPhrase();
      final probe = await openLiso(serverUrl: server.url);
      await expectLater(
        probe.recoveryLogin(recoveryPhrase: alicePhrase),
        throwsA(isA<LisoAuthException>()),
      );
      await probe.close();
      expect(newPhrase, isNot(alicePhrase));

      final res = await b1.deleteAccount();
      expect(res, isNotNull);
      expect(b1.state, LisoState.noAccount);
    });
  });
}

final Set<String> _open = {};
