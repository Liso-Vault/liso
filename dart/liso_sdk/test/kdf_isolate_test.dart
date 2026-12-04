// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart' show SessionResponse;
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_sdk/src/core/crypto_jobs.dart';
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'support.dart';

Map<String, Object?> _vectors(String name) => jsonDecode(
  File('$repoRoot/packages/crypto-spec/vectors/$name.json').readAsStringSync(),
) as Map<String, Object?>;

List<Map<String, Object?>> _cases(Map<String, Object?> v, String key) =>
    (v[key]! as List).cast<Map<String, Object?>>();

// Jobs are built in top-level functions so the closures sent to the worker capture only data.
Uint8List Function() _argonJob(String password, cr.KdfParams p) =>
    () => cr.deriveArgon2idKey(password, p);

Uint8List Function() _decryptExportJob(String passphrase, Uint8List data) =>
    () => cr.decryptExport(passphrase: passphrase, data: data).plaintext;

cr.KdfParams _params(Map<String, Object?> c) => cr.KdfParams(
  memKib: c['mem_kib']! as int,
  iterations: c['iterations']! as int,
  salt: cr.fromHex(c['salt']! as String),
);

/// Longest gap between ticks of a 5 ms periodic timer while [body] runs on this isolate.
Future<(Duration took, Duration maxGap, int ticks)> _measure(
  Future<void> Function() body,
) async {
  final sw = Stopwatch()..start();
  var last = Duration.zero;
  var maxGap = Duration.zero;
  var ticks = 0;
  final t = Timer.periodic(const Duration(milliseconds: 5), (_) {
    final now = sw.elapsed;
    if (now - last > maxGap) maxGap = now - last;
    last = now;
    ticks++;
  });
  await body();
  final took = sw.elapsed;
  t.cancel();
  if (took - last > maxGap) maxGap = took - last;
  return (took, maxGap, ticks);
}

Future<Liso> _open({
  required bool isolate,
  LisoKdfConfig kdf = LisoKdfConfig.testing,
}) => Liso.open(
  LisoConfig(
    store: MemoryLocalStore(),
    keyStore: InMemorySecureKeyStore(),
    kdf: kdf,
    kdfInIsolate: isolate,
    packs: firstPartyPacks(),
  ),
);

void main() {
  setUpAll(cr.ready);

  group(
    'worker-isolate derivations are byte-identical to the shared vectors',
    () {
      test('argon2id', () async {
        for (final c in _cases(_vectors('argon2id'), 'cases')) {
          final key = await runSecretJob(
            _argonJob(c['password']! as String, _params(c)),
            isolate: true,
          );
          expect(cr.toHex(key), c['key'], reason: c['name'] as String?);
        }
      });

      test('password slot (open, wrong password, create)', () async {
        final v = _vectors('keywrap');
        final c = _cases(v, 'password_slot').first;
        final slot = cr.fromHex(c['slot']! as String);
        final accountId = cr.fromHex(c['account_id']! as String);
        final amk = await openPasswordSlotOffloaded(
          password: c['password']! as String,
          slot: slot,
          accountId: accountId,
          isolate: true,
        );
        expect(cr.toHex(amk), c['amk']);
        final bad = _cases(v, 'password_slot_invalid').first;
        await expectLater(
          openPasswordSlotOffloaded(
            password: bad['password']! as String,
            slot: slot,
            accountId: accountId,
            isolate: true,
          ),
          throwsA(
            isA<cr.LisoCryptoException>().having(
              (e) => e.code,
              'code',
              cr.LisoErrorCode.authFailed,
            ),
          ),
        );
        // created on the worker, opened inline (random nonce, so compare by opening)
        final created = await createPasswordSlotOffloaded(
          password: 'pw',
          amk: amk,
          accountId: accountId,
          params: _params(c),
          isolate: true,
          allowWeakForTesting: true,
        );
        expect(cr.toHex(amk), c['amk'], reason: 'caller AMK must not be wiped');
        expect(
          cr.toHex(
            cr.openPasswordSlot(
              password: 'pw',
              slot: created,
              accountId: accountId,
            ),
          ),
          c['amk'],
        );
      });

      test('bip39 seed', () async {
        for (final c in _cases(_vectors('bip39'), 'liso')) {
          final seed = await mnemonicToSeedOffloaded(
            c['mnemonic']! as String,
            isolate: true,
          );
          expect(cr.toHex(seed), c['seed']);
        }
      });

      test('export', () async {
        final c = _cases(_vectors('export'), 'cases').first;
        final pt = await runSecretJob(
          _decryptExportJob(
            c['passphrase']! as String,
            cr.fromHex(c['data']! as String),
          ),
          isolate: true,
        );
        expect(cr.toHex(pt), c['plaintext']);
      });
    },
  );

  group('Liso with kdfInIsolate', () {
    late Liso liso;
    setUp(() async {
      liso = await _open(isolate: true);
      await liso.createAccount(password: 'correct horse');
    });
    tearDown(() => liso.close());

    test('unlock, wrong password, verify, change password', () async {
      await liso.lock();
      await expectLater(
        liso.unlockWithPassword('nope'),
        throwsA(isA<LisoAuthException>()),
      );
      expect(liso.state, LisoState.locked);
      await liso.unlockWithPassword('correct horse');
      expect(liso.state, LisoState.unlocked);
      expect(await liso.verifyPassword('correct horse'), isTrue);
      expect(await liso.verifyPassword('nope'), isFalse);
      await liso.changePassword('battery staple');
      await liso.lock();
      await expectLater(
        liso.unlockWithPassword('correct horse'),
        throwsA(isA<LisoAuthException>()),
      );
      await liso.unlockWithPassword('battery staple');
      expect(liso.isUnlocked, isTrue);
    });

    test('rotate recovery phrase', () async {
      final phrase = await liso.rotateRecoveryPhrase();
      expect(Liso.validateRecoveryPhrase(phrase), isTrue);
    });

    test('encrypted export: async and sync paths read each other', () async {
      await liso.items.create(
        templateId: 'liso.login',
        title: 'Bank',
        values: {'username': 'alice', 'password': 'pw-123456'},
      );
      final a = await liso.exports.exportEncryptedAsync('pass phrase');
      expect(
        ExportService.readEncrypted(a, 'pass phrase').recordCount,
        greaterThan(0),
      );
      final s = liso.exports.exportEncrypted('pass phrase');
      expect(
        (await ExportService.readEncryptedAsync(s, 'pass phrase')).recordCount,
        ExportService.readEncrypted(a, 'pass phrase').recordCount,
      );
      await expectLater(
        ExportService.readEncryptedAsync(s, 'wrong'),
        throwsA(isA<LisoAuthException>()),
      );
    });

    test('cipher tool: async and sync paths read each other', () async {
      final ct = liso.cipherTool;
      final text = await ct.encryptTextAsync('hello', passphrase: 'pp');
      expect(ct.decryptText(text, passphrase: 'pp').value, 'hello');
      final text2 = ct.encryptText('hi', passphrase: 'pp');
      expect((await ct.decryptTextAsync(text2, passphrase: 'pp')).value, 'hi');
      await expectLater(
        ct.decryptTextAsync(text2, passphrase: 'wrong'),
        throwsA(isA<LisoAuthException>()),
      );
      final amkText = await ct.encryptTextAsync('mine');
      expect((await ct.decryptTextAsync(amkText)).value, 'mine');

      final data = Uint8List.fromList(List.generate(100000, (i) => i % 251));
      final file = await ct.encryptFileAsync(data, passphrase: 'pp');
      expect(data[1], 1, reason: 'caller plaintext must not be wiped');
      expect(ct.decryptFile(file, passphrase: 'pp').value, data);
      final file2 = ct.encryptFile(data, passphrase: 'pp');
      final r = await ct.decryptFileAsync(file2, passphrase: 'pp');
      expect(r.value, data);
      expect(r.wasV1, isFalse);
    });
  });

  test('the calling isolate keeps running during a default-cost (64 MiB, t=3) unlock', () async {
    const kdf = LisoKdfConfig();
    final off = await _open(isolate: true, kdf: kdf);
    final on = await _open(isolate: false, kdf: kdf);
    try {
      await off.createAccount(password: 'correct horse');
      await on.createAccount(password: 'correct horse');
      await off.lock();
      await on.lock();

      final (offTook, offGap, offTicks) = await _measure(
        () => off.unlockWithPassword('correct horse'),
      );
      final (onTook, onGap, onTicks) = await _measure(
        () => on.unlockWithPassword('correct horse'),
      );
      // ignore: avoid_print
      print(
        'unlock on worker isolate: ${offTook.inMilliseconds} ms, '
        'longest main-isolate stall ${offGap.inMilliseconds} ms, $offTicks ticks; '
        'inline: ${onTook.inMilliseconds} ms, stall ${onGap.inMilliseconds} ms, $onTicks ticks',
      );

      expect(off.isUnlocked && on.isUnlocked, isTrue);
      // Inline, Argon2id blocks the event loop for (nearly) the whole unlock; on the worker the
      // 5 ms timer keeps ticking.
      expect(onGap, greaterThan(const Duration(milliseconds: 50)));
      expect(offTicks, greaterThanOrEqualTo(5));
      expect(offGap * 3, lessThan(offTook));
      expect(offGap, lessThan(onGap));
    } finally {
      await off.close();
      await on.close();
    }
  });

  group('AccountSocket stop() during connect leaves no timers', () {
    Future<List<Timer>> run(
      Future<void> Function(_PendingChannel ch, AccountSocket s) steps,
    ) async {
      final timers = <Timer>[];
      await runZoned(
        () async {
          final api = ApiClient(serverUrl: Uri.parse('http://x'));
          final session =
              SessionManager(
                api: api,
                accountId: 'a',
                deviceId: 'd',
                deviceSecretKey: cr.generateSigningKeyPair().secretKey,
                pqDeviceSecretKey: cr.generateMldsa65KeyPair().secretKey,
              )..adopt(
                SessionResponse(
                  accessToken: 't',
                  expiresAt: DateTime.now()
                      .add(const Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  accountId: 'a',
                  deviceId: 'd',
                ),
              );
          final ch = _PendingChannel();
          final s = AccountSocket(
            api: api,
            session: session,
            connector: (_) => ch,
          );
          s.start();
          await Future<void>.delayed(Duration.zero);
          await steps(ch, s);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          api.close();
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, d, f) {
            final t = parent.createTimer(zone, d, f);
            timers.add(t);
            return t;
          },
          createPeriodicTimer: (self, parent, zone, d, f) {
            final t = parent.createPeriodicTimer(zone, d, f);
            timers.add(t);
            return t;
          },
        ),
      );
      return timers;
    }

    test('while waiting for the socket to open (then it opens late)', () async {
      final timers = await run((ch, s) async {
        await s.stop();
        ch.opened.complete();
      });
      expect(timers.where((t) => t.isActive), isEmpty);
    });

    test('while waiting for auth_ok (then it arrives late)', () async {
      final timers = await run((ch, s) async {
        ch.opened.complete();
        await Future<void>.delayed(Duration.zero);
        await s.stop();
        ch.incoming.add('{"type":"auth_ok"}');
      });
      expect(timers.where((t) => t.isActive), isEmpty);
    });
  });
}

class _PendingChannel implements WebSocketChannel {
  final Completer<void> opened = Completer<void>();

  @override
  Future<void> get ready => opened.future;
  final StreamController<Object?> incoming =
      StreamController<Object?>.broadcast();

  @override
  Stream<Object?> get stream => incoming.stream;

  @override
  WebSocketSink get sink => _NullSink();

  @override
  int? get closeCode => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NullSink implements WebSocketSink {
  @override
  void add(Object? data) {}

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
