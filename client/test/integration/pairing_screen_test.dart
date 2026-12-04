// SPDX-License-Identifier: AGPL-3.0-only
// QR pairing end to end on the real new-device screen against the real sync server: the code
// field appears once the approving device joins, the code is accepted and the new device
// opens the vault.
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:liso/app/router.dart';
import 'package:liso/core/prefs.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../helpers.dart';
import '../widget_helpers.dart';
import 'sync_server.dart';

/// Records `POST /v1/pairing` so the test can rebuild what the QR code encodes
/// (`{pairing_id, eph_pub, server_url}`), as the approving device's scanner would read it.
class _PairingRecorder extends http.BaseClient {
  final _inner = http.Client();
  String? ephPub;
  String? pairingId;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method != 'POST' || request.url.path != '/v1/pairing') {
      return _inner.send(request);
    }
    final body = (request as http.Request).body;
    ephPub = (jsonDecode(body) as Map<String, Object?>)['eph_pub'] as String?;
    final res = await _inner.send(request);
    final bytes = await res.stream.toBytes();
    pairingId =
        (jsonDecode(utf8.decode(bytes)) as Map<String, Object?>)['pairing_id']
            as String?;
    return http.StreamedResponse(
      Stream.value(bytes),
      res.statusCode,
      headers: res.headers,
      request: res.request,
    );
  }

  @override
  void close() => _inner.close();
}

void main() {
  final skip = SyncServer.unavailableReason();

  group('pairing screen against wrangler dev', skip: skip, () {
    late SyncServer server;
    late Liso approverLiso;
    HttpOverrides? savedOverrides;

    setUpAll(() async {
      // Real sockets and HTTP to the local server (the widget test binding mocks HttpClient).
      savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = await SyncServer.start();
      approverLiso = await openTestLiso(
        serverUrl: server.url,
        deviceName: 'approver',
      );
      await approverLiso.createAccount(
        password: testPassword,
        setupCode: server.setupCode,
      );
    });

    tearDownAll(() async {
      await approverLiso.close();
      await server.stop();
      HttpOverrides.global = savedOverrides;
    });

    testWidgets('new device shows the code field, pairs and opens the vault', (
      tester,
    ) async {
      HttpOverrides.global = null;
      final prefs = await testPrefs({
        'server_mode': ServerMode.selfHosted.name,
        'self_hosted_url': server.url.toString(),
      });
      final rec = _PairingRecorder();
      final c = await pumpLisoApp(
        tester,
        testOverrides(
          prefs: prefs,
          opener: (url) => openTestLiso(
            serverUrl: url,
            deviceName: 'new device',
            httpClient: rec,
          ),
        ),
      );
      c.read(routerProvider).go('/onboarding/pair');

      Future<void> until(bool Function() ok, String what) async {
        for (var i = 0; i < 200; i++) {
          if (ok()) return;
          await settle(tester, rounds: 1);
        }
        fail('timed out waiting for $what');
      }

      await until(
        () => find.byType(QrImageView).evaluate().isNotEmpty,
        'the pairing QR',
      );
      expect(find.byKey(const Key('pair.code')), findsNothing);
      final qr = PairingQr(
        pairingId: rec.pairingId!,
        kem: KemAlgorithm.xwing,
        ephPubHash: cr.toBase64Url(cr.sha256(cr.fromBase64Url(rec.ephPub!))),
        serverUrl: server.url.toString(),
      );

      late PairingApproverSession approver;
      await tester.runAsync(() async {
        approver = await approverLiso.approvePairing(qr);
        await approver.peer;
      });

      await until(
        () => find.byKey(const Key('pair.code')).evaluate().isNotEmpty,
        'the 6-digit code field on the new device',
      );
      // The sixth digit submits the code; there is no Confirm tap.
      await tester.enterText(find.byKey(const Key('pair.code')), approver.code);
      await tester.pump();
      final newDevice = c.read(lisoProvider).requireValue;
      await until(() => newDevice.isUnlocked, 'the new device to enroll');
      await tester.runAsync(() => approver.done);
      expect(newDevice.accountId, approverLiso.accountId);
      await until(
        () =>
            c.read(routerProvider).routerDelegate.currentConfiguration.uri.path ==
            '/vault',
        'the vault after pairing',
      );
      final devices = await tester.runAsync(() => approverLiso.devices.list());
      expect(devices!.where((d) => !d.revoked), hasLength(2));
      // Tear down: unmounting the app closes the engine; let pending request timers run out.
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      await tester.pump(const Duration(minutes: 1));
    });
  });
}
