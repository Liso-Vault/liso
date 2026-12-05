// SPDX-License-Identifier: Apache-2.0
// The approver side of QR pairing against a hostile relay (crypto-spec §15.7 step 3, C6b).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_sdk/src/core/ids.dart' show b64;
import 'package:test/test.dart';

import 'support.dart';

/// A local WebSocket "server" that plays a scripted hostile pairing relay.
class _Relay {
  _Relay._(this._server);
  final HttpServer _server;
  final received = <Map<String, Object?>>[];
  WebSocket? _ws;
  void Function(Map<String, Object?> msg, _Relay relay)? onMessage;

  static Future<_Relay> start() async {
    final r = _Relay._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    r._server.listen((req) async {
      if (req.method == 'POST' && req.uri.path == '/v1/pairing/offer') {
        req.response
          ..statusCode = 201
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'pairing_id': 'cd' * 32,
              'expires_at': DateTime.now()
                  .add(const Duration(minutes: 2))
                  .millisecondsSinceEpoch,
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
  int count(String type) => received.where((m) => m['type'] == type).length;
  Future<void> close() async {
    await _ws?.close();
    await _server.close(force: true);
  }
}

void main() {
  setUpAll(cr.ready);

  late _Relay relay;
  late Liso liso;
  late PairingQr qr;
  late String ephPubB64;
  late SessionManager session;
  late ApiClient api;

  setUp(() async {
    relay = await _Relay.start();
    liso = await openLiso();
    final eph = cr.generateXWingKeyPair();
    ephPubB64 = b64(eph.publicKey);
    qr = PairingQr(
      pairingId: 'ab' * 32,
      kem: KemAlgorithm.xwing,
      ephPubHash: b64(cr.sha256(eph.publicKey)),
      serverUrl: relay.url.toString(),
    );
    api = ApiClient(serverUrl: relay.url);
    session =
        SessionManager(
          api: api,
          accountId: '0190a5b0-0000-7000-8000-000000000001',
          deviceId: '0190a5b0-0000-7000-8000-000000000002',
          deviceSecretKey: Uint8List(64),
          pqDeviceSecretKey: Uint8List(cr.mldsa65SecretKeyBytes),
        )..adopt(
          SessionResponse(
            accessToken: 'tok',
            expiresAt: DateTime.now()
                .add(const Duration(hours: 1))
                .millisecondsSinceEpoch,
            accountId: '0190a5b0-0000-7000-8000-000000000001',
            deviceId: '0190a5b0-0000-7000-8000-000000000002',
          ),
        );
  });

  tearDown(() async {
    await relay.close();
    await liso.close();
  });

  Map<String, Object?> peerInfo() => {
    'type': 'peer_info',
    'pairing_id': qr.pairingId,
    'kem': 'xwing',
    'eph_pub': ephPubB64,
    'platform': 'ios',
    'device_name': 'attacker',
    'country': null,
    'city': null,
  };

  void hello(Map<String, Object?> m, _Relay r) {
    if (m['type'] == 'hello_approver') {
      r.send({'type': 'hello_ok', 'role': 'approver', 'expires_at': 0});
      r.send(peerInfo());
    }
  }

  test('cancels after 3 locally failed proofs whatever attempts_left the server reports', () async {
    var guess = 0;
    relay.onMessage = (m, r) {
      hello(m, r);
      if (m['type'] == 'hello_approver') {
        // A hostile relay floods guesses and never lowers attempts_left.
        for (var i = 0; i < 10; i++) {
          r.send({'type': 'code_proof', 'mac': b64(cr.randomBytes(32))});
        }
      }
      if (m['type'] == 'code_result') {
        guess++;
        r.send({'type': 'code_verdict', 'ok': false, 'attempts_left': 3});
      }
    };
    final s = await PairingApproverSession.join(
      liso: liso,
      api: api,
      session: session,
      qr: qr,
      connector: (u) => defaultWebSocketConnector(u),
    );
    await expectLater(s.done, throwsA(isA<LisoSecurityException>()));
    await eventually(() => relay.count('cancel') == 1);
    expect(relay.count('code_result'), 3);
    expect(relay.count('grant'), 0);
    expect(guess, 3);
    expect(s.attemptsLeft, 0);
  });

  test(
    'does not release the grant when the server says ok for a rejected proof',
    () async {
      relay.onMessage = (m, r) {
        hello(m, r);
        if (m['type'] == 'hello_approver') {
          r.send({'type': 'code_proof', 'mac': b64(cr.randomBytes(32))});
        }
        if (m['type'] == 'code_result') {
          r.send({'type': 'code_verdict', 'ok': true, 'attempts_left': 3});
        }
      };
      final s = await PairingApproverSession.join(
        liso: liso,
        api: api,
        session: session,
        qr: qr,
        connector: (u) => defaultWebSocketConnector(u),
      );
      await expectLater(s.done, throwsA(isA<LisoSecurityException>()));
      await eventually(() => relay.count('cancel') == 1);
      expect(
        relay.received.where((m) => m['type'] == 'code_result').single['ok'],
        isFalse,
      );
      expect(relay.count('grant'), 0);
    },
  );

  test('a malformed proof counts as a failed attempt', () async {
    relay.onMessage = (m, r) {
      hello(m, r);
      if (m['type'] == 'hello_approver') {
        r.send({'type': 'code_proof', 'mac': '!!not-base64!!'});
      }
      if (m['type'] == 'code_result') {
        r.send({'type': 'code_verdict', 'ok': false, 'attempts_left': 2});
      }
    };
    final s = await PairingApproverSession.join(
      liso: liso,
      api: api,
      session: session,
      qr: qr,
      connector: (u) => defaultWebSocketConnector(u),
    );
    await eventually(() => relay.count('code_result') == 1);
    expect(relay.received.last['ok'], isFalse);
    await eventually(() => s.attemptsLeft == 2);
    final done = expectLater(s.done, throwsA(isA<LisoStateException>()));
    await s.cancel();
    await done;
  });

  test('offer pairing aborts if peer_info join_mac does not match join_key', () async {
    relay.onMessage = (m, r) {
      if (m['type'] == 'hello_approver') {
        r.send({'type': 'hello_ok', 'role': 'approver', 'expires_at': 0});
        // Hostile relay substitutes an attacker eph_pub with a forged join_mac.
        r.send({
          'type': 'peer_info',
          'pairing_id': 'cd' * 32,
          'kem': 'xwing',
          'eph_pub': ephPubB64,
          'platform': 'ios',
          'device_name': 'attacker',
          'country': null,
          'city': null,
          'join_mac': b64(cr.randomBytes(32)),
        });
      }
    };
    final s = await PairingOfferSession.start(
      liso: liso,
      api: api,
      session: session,
    );
    await expectLater(s.done, throwsA(isA<LisoSecurityException>()));
    expect(relay.count('grant'), 0);
    await eventually(() => relay.count('cancel') == 1);
  });

  test(
    'offer pairing aborts on unprompted server code_verdict before approve()',
    () async {
      late PairingOfferSession s;
      relay.onMessage = (m, r) {
        if (m['type'] == 'hello_approver') {
          r.send({'type': 'hello_ok', 'role': 'approver', 'expires_at': 0});
          final joinKey = cr.fromBase64Url(s.qr.joinKey);
          final validMac = b64(
            pairingJoinMac(
              joinKey,
              PairingCodeTranscript(
                pairingId: s.qr.pairingId,
                kem: KemAlgorithm.xwing,
                ephPubHash: b64(cr.sha256(cr.fromBase64Url(ephPubB64))),
                platform: DevicePlatform.ios,
              ),
            ),
          );
          r.send({
            'type': 'peer_info',
            'pairing_id': s.qr.pairingId,
            'kem': 'xwing',
            'eph_pub': ephPubB64,
            'platform': 'ios',
            'device_name': 'iPhone',
            'country': 'PH',
            'city': 'Manila',
            'join_mac': validMac,
          });
          // Server tries to force grant release without user calling approve().
          r.send({'type': 'code_verdict', 'ok': true, 'attempts_left': 3});
        }
      };
      s = await PairingOfferSession.start(
        liso: liso,
        api: api,
        session: session,
      );
      await expectLater(s.done, throwsA(isA<LisoSecurityException>()));
      expect(relay.count('grant'), 0);
      await eventually(() => relay.count('cancel') == 1);
    },
  );
}
