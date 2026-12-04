// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_sdk/src/core/wire_formats.dart';
import 'package:test/test.dart';

http.Response _json(
  int status,
  Object body, {
  Map<String, String> headers = const {},
}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json', ...headers},
);

void main() {
  setUpAll(cr.ready);

  group('ApiClient', () {
    test('sends the client version and maps typed errors', () async {
      final seen = <http.BaseRequest>[];
      final api = ApiClient(
        serverUrl: Uri.parse('https://sync.example/'),
        clientVersion: '2.0.7',
        httpClient: MockClient((r) async {
          seen.add(r);
          if (r.url.path == '/v1/meta') {
            return _json(
              200,
              {
                'server': 'liso-sync',
                'protocol': 1,
                'server_version': '2.0.0',
                'min_client_version': '2.0.0',
                'capabilities': {
                  'files': true,
                  'registration_mode': 'owner',
                  'setup_required': false,
                  'pairing': true,
                  'max_record_bytes': 262144,
                  'file_part_bytes': 8388608,
                  'max_mutations_per_batch': 100,
                },
                'time': 1,
              },
              headers: {'x-liso-min-client-version': '2.0.0'},
            );
          }
          return _json(403, {
            'error': {
              'code': 'forbidden',
              'message': 'no',
              'details': {'x': 1},
            },
          });
        }),
      );
      expect(api.serverUrl.toString(), 'https://sync.example');
      final m = await api.meta();
      expect(m.capabilities.filePartBytes, 8388608);
      expect(seen.first.headers['X-Liso-Client-Version'], '2.0.7');
      expect(api.minClientVersion, '2.0.0');
      api.tokenProvider = ({bool forceRefresh = false}) async => 't';
      await expectLater(
        api.vaults(),
        throwsA(
          isA<LisoApiException>()
              .having((e) => e.code, 'code', ErrorCode.forbidden)
              .having((e) => e.status, 'status', 403)
              .having((e) => e.details, 'details', {'x': 1}),
        ),
      );
      expect(seen.last.headers['Authorization'], 'Bearer t');
      expect(api.accountSocketUri('a', 'd').scheme, 'wss');
    });

    test('426 becomes LisoClientOutdatedException; unknown codes keep the wire code', () async {
      var n = 0;
      final api = ApiClient(
        serverUrl: Uri.parse('http://x'),
        httpClient: MockClient(
          (r) async => n++ == 0
              ? _json(
                  426,
                  {
                    'error': {'code': 'client_outdated', 'message': 'update'},
                  },
                  headers: {'x-liso-min-client-version': '2.1.0'},
                )
              : _json(418, {
                  'error': {'code': 'teapot', 'message': '?'},
                }),
        ),
      );
      await expectLater(
        api.challenge(),
        throwsA(
          isA<LisoClientOutdatedException>().having(
            (e) => e.minClientVersion,
            'min',
            '2.1.0',
          ),
        ),
      );
      await expectLater(
        api.challenge(),
        throwsA(
          isA<LisoApiException>()
              .having((e) => e.code, 'code', isNull)
              .having((e) => e.wireCode, 'wire', 'teapot'),
        ),
      );
    });

    test('401 token_expired retries once with a fresh token', () async {
      final tokens = <bool>[];
      var calls = 0;
      final api = ApiClient(
        serverUrl: Uri.parse('http://x'),
        httpClient: MockClient((r) async {
          calls++;
          if (r.headers['Authorization'] == 'Bearer old') {
            return _json(401, {
              'error': {'code': 'token_expired', 'message': 'x'},
            });
          }
          return _json(200, {'vaults': <Object>[]});
        }),
        tokenProvider: ({bool forceRefresh = false}) async {
          tokens.add(forceRefresh);
          return forceRefresh ? 'new' : 'old';
        },
      );
      expect(await api.vaults(), isEmpty);
      expect(tokens, [false, true]);
      expect(calls, 2);
    });

    test('network failures become LisoNetworkException', () async {
      final api = ApiClient(
        serverUrl: Uri.parse('http://x'),
        httpClient: MockClient((r) async => throw http.ClientException('down')),
      );
      await expectLater(api.meta(), throwsA(isA<LisoNetworkException>()));
    });

    test('changes and range download build the right requests', () async {
      final reqs = <http.Request>[];
      final api = ApiClient(
        serverUrl: Uri.parse('http://x'),
        tokenProvider: ({bool forceRefresh = false}) async => 't',
        httpClient: MockClient((r) async {
          reqs.add(r);
          if (r.url.path.endsWith('/changes')) {
            return _json(200, {
              'vault_id': 'v',
              'records': <Object>[],
              'next_since': 5,
              'has_more': false,
              'current_seq': 5,
              'current_epoch': 1,
            });
          }
          return http.Response.bytes([1, 2, 3], 206);
        }),
      );
      final c = await api.changes('v', since: 3);
      expect(c.nextSince, 5);
      expect(reqs.first.url.queryParameters, {'since': '3', 'limit': '500'});
      expect(await api.downloadFile('v', 'f', start: 10, endInclusive: 20), [
        1,
        2,
        3,
      ]);
      expect(reqs.last.headers['Range'], 'bytes=10-20');
    });
  });

  group('SessionManager', () {
    test(
      'renews by hybrid-signing a challenge; concurrent callers share one renewal',
      () async {
        final kp = cr.generateSigningKeyPair();
        final pqKp = cr.generateMldsa65KeyPair();
        var sessions = 0;
        final clock = FakeClock();
        late ApiClient api;
        api = ApiClient(
          serverUrl: Uri.parse('http://x'),
          httpClient: MockClient((r) async {
            if (r.url.path == '/v1/auth/challenge') {
              return _json(200, {
                'challenge': 'ch-${sessions + 1}',
                'expires_at': 0,
              });
            }
            final body = jsonDecode(r.body) as Map<String, Object?>;
            final st = AuthStatement(
              challenge: body['challenge']! as String,
              accountId: 'acc',
              deviceId: 'dev',
            );
            final msg = signingBytes(SignaturePurpose.auth, st.toJson());
            expect(
              cr.verifyDetached(
                cr.fromBase64Url(body['signature']! as String),
                msg,
                kp.publicKey,
              ),
              isTrue,
            );
            expect(
              cr.mldsa65Verify(
                cr.fromBase64Url(body['pq_signature']! as String),
                msg,
                pqKp.publicKey,
              ),
              isTrue,
            );
            sessions++;
            return _json(200, {
              'access_token': 'tok$sessions',
              'token_type': 'Bearer',
              'expires_at': clock.nowMs() + 300000,
              'account_id': 'acc',
              'device_id': 'dev',
            });
          }),
        );
        final edSk = Uint8List.fromList(kp.secretKey);
        final pqSk = Uint8List.fromList(pqKp.secretKey);
        final s = SessionManager(
          api: api,
          accountId: 'acc',
          deviceId: 'dev',
          deviceSecretKey: edSk,
          pqDeviceSecretKey: pqSk,
          pqDevicePublicKey: pqKp.publicKey,
          clock: clock,
        );
        final r = await Future.wait([s.token(), s.token(), s.token()]);
        expect(r, ['tok1', 'tok1', 'tok1']);
        expect(sessions, 1);
        clock.advance(
          const Duration(minutes: 4, seconds: 40),
        ); // inside the renew margin
        expect(await s.token(), 'tok2');
        expect(await s.token(forceRefresh: true), 'tok3');
        s.dispose();
        expect(edSk.every((b) => b == 0), isTrue);
        expect(pqSk.every((b) => b == 0), isTrue);
        expect(api.tokenProvider, isNull);
        expect(() => s.token(), throwsA(isA<LisoLockedException>()));
      },
    );

    test('device_revoked calls onRevoked', () async {
      final api = ApiClient(
        serverUrl: Uri.parse('http://x'),
        httpClient: MockClient(
          (r) async => r.url.path.endsWith('challenge')
              ? _json(200, {'challenge': 'c', 'expires_at': 0})
              : _json(403, {
                  'error': {'code': 'device_revoked', 'message': 'gone'},
                }),
        ),
      );
      final s = SessionManager(
        api: api,
        accountId: 'a',
        deviceId: 'd',
        deviceSecretKey: cr.generateSigningKeyPair().secretKey,
        pqDeviceSecretKey: cr.generateMldsa65KeyPair().secretKey,
      );
      var revoked = false;
      s.onRevoked = () => revoked = true;
      await expectLater(s.token(), throwsA(isA<LisoDeviceRevokedException>()));
      expect(revoked, isTrue);
    });
  });

  test('AccountSocket backoff grows, caps and jitters', () {
    final api = ApiClient(serverUrl: Uri.parse('http://x'));
    final s = AccountSocket(
      api: api,
      session: SessionManager(
        api: api,
        accountId: 'a',
        deviceId: 'd',
        deviceSecretKey: cr.generateSigningKeyPair().secretKey,
        pqDeviceSecretKey: cr.generateMldsa65KeyPair().secretKey,
      ),
      random: Random(1),
    );
    for (var n = 0; n < 20; n++) {
      final base = min(500 * pow(2, n), 60000);
      final d = s.backoffFor(n).inMilliseconds;
      expect(d, inInclusiveRange((base * 0.5).floor(), (base * 1.5).ceil()));
    }
  });

  group('wire formats', () {
    test('password and recovery slots round-trip through contracts JSON', () {
      final amk = cr.generateKey();
      final accountId = newUuidV7();
      final scope = cr.uuidToBytes(accountId);
      final ps = cr.createPasswordSlot(
        password: 'pw',
        amk: amk,
        accountId: scope,
        params: cr.KdfParams(
          memKib: 8192,
          iterations: 1,
          parallelism: 1,
          salt: cr.randomBytes(16),
        ),
        allowWeakForTesting: true,
      );
      final wire = passwordSlotToWire(ps);
      expect(wire.kdf!.mKib, 8192);
      final back = passwordSlotFromWire(
        AccountSlot.fromJson(
          jsonDecode(jsonEncode(wire.toJson())) as Map<String, Object?>,
        ),
      );
      expect(back, ps);
      expect(
        cr.openPasswordSlot(password: 'pw', slot: back, accountId: scope),
        amk,
      );
      final rs = cr.createRecoverySlot(
        recoveryKek: cr.generateKey(),
        amk: amk,
        accountId: scope,
      );
      expect(recoverySlotFromWire(recoverySlotToWire(rs)), rs);
    });

    test('shared vault key entries (v3) verify signer and recipient', () {
      final alice = cr.generateAccountKeyset();
      final bob = cr.generateAccountKeyset();
      final eve = cr.generateAccountKeyset();
      final vaultId = newUuidV7();
      final vk = cr.generateKey();
      final e = sharedVaultKeyEntry(
        vaultId: vaultId,
        epoch: 3,
        vaultKey: vk,
        signerIdentityPublicKey: alice.identityPublicKey,
        signerIdentitySecretKey: alice.identitySecretKey,
        signerPqIdentityPublicKey: alice.pqIdentityPublicKey,
        signerPqIdentitySecretKey: alice.pqIdentitySecretKey,
        recipientIdentityPublicKey: bob.identityPublicKey,
        recipientPqSharingPublicKey: bob.pqSharingPublicKey,
      );
      Uint8List open({
        int epoch = 3,
        Uint8List? signerEd,
        Uint8List? signerPq,
        String? vid,
      }) => openSharedVaultKeyEntry(
        vaultId: vid ?? vaultId,
        epoch: epoch,
        entry: e,
        signerIdentityPublicKey: signerEd ?? alice.identityPublicKey,
        signerPqIdentityPublicKey: signerPq ?? alice.pqIdentityPublicKey,
        recipientIdentityPublicKey: bob.identityPublicKey,
        recipientPqSharingPublicKey: bob.pqSharingPublicKey,
        recipientPqSharingSecretKey: bob.pqSharingSecretKey,
      );
      expect(open(), vk);
      expect(() => open(epoch: 4), throwsA(isA<LisoSecurityException>()));
      expect(
        () => open(signerEd: eve.identityPublicKey),
        throwsA(isA<LisoSecurityException>()),
      );
      expect(
        () => open(signerPq: eve.pqIdentityPublicKey),
        throwsA(isA<LisoSecurityException>()),
      );
      expect(
        () => open(vid: newUuidV7()),
        throwsA(isA<LisoSecurityException>()),
      );
    });

    test('pairing grant payload v2 encodes canonically and validates', () {
      final info = AccountInfo(
        accountId: newUuidV7(),
        lisoId: 'AAAAAAAAAAAAAAAA',
        identityPubkey: 'x',
        recoveryAuthPubkey: 'z',
        pqSharingPubkey: 'pq-sh',
        pqIdentityPubkey: 'pq-id',
        pqRecoveryAuthPubkey: 'pq-ra',
        keyBindingSig: 'kb',
        pqKeyBindingSig: 'pq-kb',
        bundle: AccountBundle(
          slots: const [],
          wrappedKeyset: const WrappedKey(
            v: 1,
            alg: 'xchacha20poly1305-ietf',
            kid: 'amk',
            nonce: 'n',
            ct: 'c',
          ),
        ),
        bundleVersion: 1,
        isAdmin: false,
        createdAt: 1,
      );
      final g = PairingGrantPayload(
        pairingId: 'ab' * 32,
        accountId: info.accountId,
        amk: cr.generateKey(),
        account: info,
      );
      final d = PairingGrantPayload.decode(g.encode());
      expect(d.pairingId, g.pairingId);
      expect(d.amk, g.amk);
      expect(d.account.accountId, info.accountId);
      expect(g.toString(), isNot(contains(cr.toBase64Url(g.amk))));
      expect(
        () => PairingGrantPayload.decode(
          Uint8List.fromList(utf8.encode('{"v":1}')),
        ),
        throwsA(isA<LisoSecurityException>()),
      );
    });

    test('Liso ID display and wire forms', () {
      final ks = cr.generateAccountKeyset();
      final w = wireLisoId(ks.identityPublicKey, ks.pqIdentityPublicKey);
      expect(w, matches(RegExp(r'^[A-Z2-7]{16}$')));
      expect(
        displayLisoId(w),
        cr.lisoId(ks.identityPublicKey, ks.pqIdentityPublicKey),
      );
    });
  });
}
