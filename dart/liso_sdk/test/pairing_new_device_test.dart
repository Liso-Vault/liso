// SPDX-License-Identifier: Apache-2.0
// The new device's side of QR pairing against a scripted relay (PLAN §5.3).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

/// Answers `POST /v1/pairing` and plays the pairing socket.
class _Relay {
  _Relay._(this._server);
  final HttpServer _server;
  final received = <Map<String, Object?>>[];
  WebSocket? _ws;
  void Function(Map<String, Object?> msg, _Relay relay)? onMessage;

  static Future<_Relay> start() async {
    final r = _Relay._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    r._server.listen((req) async {
      if (!WebSocketTransformer.isUpgradeRequest(req)) {
        await req.drain<void>();
        req.response
          ..statusCode = 201
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'pairing_id': 'ab' * 32,
              'secret': 'c2VjcmV0',
              'expires_at': DateTime.now().millisecondsSinceEpoch + 120000,
            }),
          );
        await req.response.close();
        return;
      }
      final ws = await WebSocketTransformer.upgrade(req);
      r._ws = ws;
      ws.listen((raw) {
        final m = jsonDecode(raw as String) as Map<String, Object?>;
        r.received.add(m);
        r.onMessage?.call(m, r);
      });
    });
    return r;
  }

  Uri get url => Uri.parse('http://127.0.0.1:${_server.port}');
  void send(Map<String, Object?> m) => _ws?.add(jsonEncode(m));
  Future<void> close() async {
    await _ws?.close();
    await _server.close(force: true);
  }
}

void main() {
  setUpAll(cr.ready);

  late _Relay relay;
  late Liso liso;

  setUp(() async {
    relay = await _Relay.start();
    liso = await openLiso();
  });

  tearDown(() async {
    await relay.close();
    await liso.close();
  });

  Future<PairingNewDeviceSession> start() => PairingNewDeviceSession.start(
    liso: liso,
    api: ApiClient(serverUrl: relay.url),
    platform: DevicePlatform.ios,
    connector: (u) => defaultWebSocketConnector(u),
  );

  test('goes waitingForApprover → approverJoined (the status the code field keys on)', () async {
    relay.onMessage = (m, r) {
      if (m['type'] == 'hello_new') {
        r.send({'type': 'hello_ok', 'role': 'new', 'expires_at': 0});
        r.send({'type': 'approver_joined'});
      }
    };
    final s = await start();
    final seen = <PairingStatus>[];
    final sub = s.statusChanges.listen(seen.add);
    await eventually(() => s.status == PairingStatus.approverJoined);
    expect(seen, [
      PairingStatus.waitingForApprover,
      PairingStatus.approverJoined,
    ]);
    // `waitingForCode` is the approver's status; the new device never reaches it.
    expect(seen, isNot(contains(PairingStatus.waitingForCode)));
    await sub.cancel();
    final done = expectLater(s.done, throwsA(isA<LisoStateException>()));
    await s.cancel();
    await done;
  });

  test(
    'a code verdict resolves submitCode and keeps the session open',
    () async {
      relay.onMessage = (m, r) {
        if (m['type'] == 'hello_new') {
          r.send({'type': 'hello_ok', 'role': 'new', 'expires_at': 0});
          r.send({'type': 'approver_joined'});
        }
        if (m['type'] == 'code_proof') {
          r.send({'type': 'code_verdict', 'ok': false, 'attempts_left': 2});
        }
      };
      final s = await start();
      await eventually(() => s.status == PairingStatus.approverJoined);
      expect(await s.submitCode('123456'), isFalse);
      expect(s.attemptsLeft, 2);
      expect(s.status, PairingStatus.codeRejected);
      final done = expectLater(s.done, throwsA(isA<LisoStateException>()));
      await s.cancel();
      await done;
    },
  );

  test(
    'a relay error for the proof fails submitCode instead of hanging',
    () async {
      relay.onMessage = (m, r) {
        if (m['type'] == 'hello_new') {
          r.send({'type': 'hello_ok', 'role': 'new', 'expires_at': 0});
        }
        if (m['type'] == 'code_proof') {
          r.send({
            'type': 'error',
            'code': 'conflict',
            'message': 'no approver connected',
          });
        }
      };
      final s = await start();
      await eventually(() => s.status == PairingStatus.waitingForApprover);
      await expectLater(
        s.submitCode('123456').timeout(const Duration(seconds: 5)),
        throwsA(isA<LisoApiException>()),
      );
      // Not fatal: the user can retry once the approver connects.
      expect(s.status, PairingStatus.waitingForApprover);
      final done = expectLater(s.done, throwsA(isA<LisoStateException>()));
      await s.cancel();
      await done;
    },
  );
}
