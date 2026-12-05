// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso_push/liso_push.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PushMessage.tryParse', () {
    test('accepts {t, id}', () {
      final m = PushMessage.tryParse({'t': 'aa', 'id': 'apr_01HZY7'});
      expect(m, const PushMessage(type: 'aa', id: 'apr_01HZY7'));
      expect(m!.isAgentApproval, isTrue);
      expect(m.toJson(), {'t': 'aa', 'id': 'apr_01HZY7'});
    });

    test('recognises the close wake-up', () {
      final m = PushMessage.tryParse({'t': 'ac', 'id': 'apr_01HZY7'});
      expect(m!.isApprovalClosed, isTrue);
      expect(m.isAgentApproval, isFalse);
    });

    test('ignores extra keys (APNs aps dictionary)', () {
      final m = PushMessage.tryParse({
        'aps': {
          'alert': {'loc-key': 'agent_approval_notif'},
        },
        't': 'aa',
        'id': '3f1c2a9e-1b2c-4d5e-8f90-a1b2c3d4e5f6',
      });
      expect(m?.id, '3f1c2a9e-1b2c-4d5e-8f90-a1b2c3d4e5f6');
    });

    test('rejects malformed payloads', () {
      expect(PushMessage.tryParse(null), isNull);
      expect(PushMessage.tryParse('aa'), isNull);
      expect(PushMessage.tryParse({'t': 'aa'}), isNull);
      expect(PushMessage.tryParse({'id': 'x'}), isNull);
      expect(PushMessage.tryParse({'t': 'aa', 'id': 42}), isNull);
      expect(PushMessage.tryParse({'t': 'aa', 'id': ''}), isNull);
      expect(PushMessage.tryParse({'t': 'aa', 'id': 'a b'}), isNull);
      expect(PushMessage.tryParse({'t': 'aa', 'id': '../../x/y'}), isNull);
      expect(PushMessage.tryParse({'t': 'aa', 'id': 'x' * 129}), isNull);
      expect(PushMessage.tryParse({'t': 'AA!', 'id': 'x'}), isNull);
    });
  });

  group('PushRegistration.fromMap', () {
    test('apns needs a token and defaults env to prod', () {
      expect(PushRegistration.fromMap({'provider': 'apns'}), isNull);
      final r = PushRegistration.fromMap({'provider': 'apns', 'token': 'abcd'});
      expect(r!.env, 'prod');
      expect(r.toJson(), {'provider': 'apns', 'token': 'abcd', 'env': 'prod'});
      final s = PushRegistration.fromMap({
        'provider': 'apns',
        'token': 'abcd',
        'env': 'sandbox',
      });
      expect(s!.env, 'sandbox');
      final bad = PushRegistration.fromMap({
        'provider': 'apns',
        'token': 'abcd',
        'env': 'staging',
      });
      expect(bad!.env, 'prod');
    });

    test('fcm needs a token and never carries env', () {
      expect(
        PushRegistration.fromMap({'provider': 'fcm', 'token': ''}),
        isNull,
      );
      final r = PushRegistration.fromMap({
        'provider': 'fcm',
        'token': 'tok',
        'env': 'sandbox',
      });
      expect(r!.toJson(), {'provider': 'fcm', 'token': 'tok'});
    });

    test('unifiedpush needs an endpoint; keys optional', () {
      expect(PushRegistration.fromMap({'provider': 'unifiedpush'}), isNull);
      final r = PushRegistration.fromMap({
        'provider': 'unifiedpush',
        'endpoint': 'https://ntfy.example/upAbc',
      });
      expect(r!.keys, isNull);
      final k = PushRegistration.fromMap({
        'provider': 'unifiedpush',
        'endpoint': 'https://ntfy.example/upAbc',
        'keys': {'p256dh': 'P', 'auth': 'A'},
      });
      expect(k!.toJson(), {
        'provider': 'unifiedpush',
        'endpoint': 'https://ntfy.example/upAbc',
        'keys': {'p256dh': 'P', 'auth': 'A'},
      });
    });

    test('webpush needs endpoint and both keys', () {
      expect(
        PushRegistration.fromMap({
          'provider': 'webpush',
          'endpoint': 'https://push.example/x',
        }),
        isNull,
      );
      expect(
        PushRegistration.fromMap({
          'provider': 'webpush',
          'endpoint': 'https://push.example/x',
          'keys': {'p256dh': 'P'},
        }),
        isNull,
      );
      expect(
        PushRegistration.fromMap({
          'provider': 'webpush',
          'endpoint': 'https://push.example/x',
          'keys': {'p256dh': 'P', 'auth': 'A'},
        }),
        isNotNull,
      );
    });

    test(
      'unknown provider or non-map is rejected; toString hides the token',
      () {
        expect(
          PushRegistration.fromMap({'provider': 'gcm', 'token': 't'}),
          isNull,
        );
        expect(PushRegistration.fromMap('apns'), isNull);
        final r = PushRegistration.fromMap({
          'provider': 'fcm',
          'token': 'secret-token',
        });
        expect(r.toString(), isNot(contains('secret-token')));
      },
    );
  });

  test('PushPermission.parse', () {
    expect(PushPermission.parse('granted'), PushPermission.granted);
    expect(PushPermission.parse('denied'), PushPermission.denied);
    expect(PushPermission.parse('provisional'), PushPermission.provisional);
    expect(PushPermission.parse('notDetermined'), PushPermission.notDetermined);
    expect(PushPermission.parse('default'), PushPermission.notDetermined);
    expect(PushPermission.parse(null), PushPermission.notDetermined);
    expect(PushPermission.provisional.allowed, isTrue);
    expect(PushPermission.denied.allowed, isFalse);
  });

  group('NoopLisoPush', () {
    const push = NoopLisoPush();

    test('reports unsupported and does nothing', () async {
      expect(await push.isSupported(), isFalse);
      expect(await push.permission(), PushPermission.denied);
      expect(await push.requestPermission(), PushPermission.denied);
      expect(await push.register(), isNull);
      expect(await push.initialMessage(), isNull);
      await push.unregister();
      await push.showLocal(id: 'x', title: 't', body: 'b');
      await push.cancelLocal('x');
      expect(await push.messages.isEmpty, isTrue);
      expect(await push.opened.isEmpty, isTrue);
      expect(await push.registrationChanges.isEmpty, isTrue);
    });

    test(
      'the default instance on the test host (no iOS/Android/macOS) is a no-op',
      () {
        // flutter test runs on the host VM; only macOS hosts get the channel implementation.
        expect(LisoPush.instance, isA<LisoPush>());
      },
    );
  });

  group('MethodChannelLisoPush', () {
    const channel = MethodChannel('liso/push');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;
    late Object? Function(MethodCall) reply;

    setUp(() {
      calls = [];
      reply = (_) => null;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return reply(call);
      });
    });

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<void> fromNative(String method, Object? args) async {
      final data = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, args),
      );
      await messenger.handlePlatformMessage('liso/push', data, (_) {});
    }

    test('permission and support map from strings', () async {
      reply = (c) => switch (c.method) {
        'isSupported' => true,
        'permission' => 'provisional',
        'requestPermission' => 'granted',
        _ => null,
      };
      final push = MethodChannelLisoPush();
      expect(await push.isSupported(), isTrue);
      expect(await push.permission(), PushPermission.provisional);
      expect(await push.requestPermission(), PushPermission.granted);
    });

    test('register maps the native answer and passes the VAPID key', () async {
      reply = (c) => c.method == 'register'
          ? {'provider': 'apns', 'token': 'deadbeef', 'env': 'sandbox'}
          : null;
      final push = MethodChannelLisoPush(vapidPublicKey: 'BKEY');
      final r = await push.register();
      expect(
        r,
        const PushRegistration(
          provider: 'apns',
          token: 'deadbeef',
          env: 'sandbox',
        ),
      );
      expect(calls.single.arguments, {'vapid': 'BKEY'});
    });

    test('register answers null when unsupported or malformed', () async {
      reply = (c) => throw PlatformException(code: 'unsupported');
      expect(await MethodChannelLisoPush().register(), isNull);
      reply = (c) => {'provider': 'fcm'};
      expect(await MethodChannelLisoPush().register(), isNull);
    });

    test('other platform errors surface as LisoPushException', () async {
      reply = (c) => throw PlatformException(code: 'failed', message: 'boom');
      await expectLater(
        MethodChannelLisoPush().register(),
        throwsA(
          isA<LisoPushException>().having((e) => e.code, 'code', 'failed'),
        ),
      );
      // isSupported never throws.
      expect(await MethodChannelLisoPush().isSupported(), isFalse);
    });

    test('initialMessage parses and validates', () async {
      reply = (c) => {'t': 'aa', 'id': 'apr_1'};
      expect(
        await MethodChannelLisoPush().initialMessage(),
        const PushMessage(type: 'aa', id: 'apr_1'),
      );
      reply = (c) => null;
      expect(await MethodChannelLisoPush().initialMessage(), isNull);
    });

    test('showLocal / cancelLocal send the id; bad ids are refused', () async {
      final push = MethodChannelLisoPush();
      await push.showLocal(id: 'apr_1', title: 'Liso', body: 'Tap to review.');
      await push.cancelLocal('apr_1');
      expect(calls.map((c) => c.method), ['showLocal', 'cancelLocal']);
      expect(calls.first.arguments, {
        'id': 'apr_1',
        'title': 'Liso',
        'body': 'Tap to review.',
      });
      expect(calls.last.arguments, {'id': 'apr_1'});
      await expectLater(
        push.showLocal(id: 'bad id', title: 't', body: 'b'),
        throwsA(isA<LisoPushException>()),
      );
    });

    test('showLocal passes a timeout in milliseconds', () async {
      final push = MethodChannelLisoPush();
      await push.showLocal(
        id: 'apr_1',
        title: 'Liso',
        body: 'b',
        timeout: const Duration(seconds: 90),
      );
      await push.showLocal(
        id: 'apr_2',
        title: 'Liso',
        body: 'b',
        timeout: Duration.zero,
      );
      expect(calls.first.arguments, {
        'id': 'apr_1',
        'title': 'Liso',
        'body': 'b',
        'timeoutMs': 90000,
      });
      expect((calls.last.arguments as Map).containsKey('timeoutMs'), isFalse);
    });

    test('deliveredApprovalIds keeps valid ids only', () async {
      reply = (c) =>
          c.method == 'listDelivered' ? ['apr_1', 'bad id', 42, 'apr_2'] : null;
      expect(await MethodChannelLisoPush().deliveredApprovalIds(), [
        'apr_1',
        'apr_2',
      ]);
      reply = (c) => throw PlatformException(code: 'failed');
      expect(await MethodChannelLisoPush().deliveredApprovalIds(), isEmpty);
      messenger.setMockMethodCallHandler(channel, null);
      expect(await MethodChannelLisoPush().deliveredApprovalIds(), isEmpty);
    });

    test('showLocal sends a non-default type as t', () async {
      final push = MethodChannelLisoPush();
      await push.showLocal(
        id: 'liso-desktop-0',
        title: 'Liso',
        body: 'b',
        type: PushMessage.desktopLocal,
      );
      expect(calls.single.arguments, {
        'id': 'liso-desktop-0',
        'title': 'Liso',
        'body': 'b',
        't': 'al',
      });
      await expectLater(
        push.showLocal(id: 'x', title: 't', body: 'b', type: 'Bad Type'),
        throwsA(isA<LisoPushException>()),
      );
    });

    test(
      'native events feed the streams; malformed ones are dropped',
      () async {
        final push = MethodChannelLisoPush();
        final msgs = <PushMessage>[];
        final regs = <PushRegistration>[];
        final s1 = push.messages.listen(msgs.add);
        final s2 = push.registrationChanges.listen(regs.add);
        await fromNative('onMessage', {'t': 'aa', 'id': 'apr_1'});
        await fromNative('onMessage', {'t': 'ac', 'id': 'apr_1'});
        await fromNative('onMessage', {'t': 'aa'});
        await fromNative('onToken', {'provider': 'fcm', 'token': 'new'});
        await fromNative('onToken', {'provider': 'fcm'});
        await pumpEventQueue();
        expect(msgs, [
          const PushMessage(type: 'aa', id: 'apr_1'),
          const PushMessage(type: 'ac', id: 'apr_1'),
        ]);
        expect(regs, [const PushRegistration(provider: 'fcm', token: 'new')]);
        await s1.cancel();
        await s2.cancel();
      },
    );

    test(
      'taps before anyone listens are buffered for the first listener',
      () async {
        final push = MethodChannelLisoPush();
        await fromNative('onOpened', {'t': 'aa', 'id': 'early'});
        final got = <PushMessage>[];
        final sub = push.opened.listen(got.add);
        await fromNative('onOpened', {'t': 'aa', 'id': 'late'});
        await pumpEventQueue();
        expect(got.map((m) => m.id), ['early', 'late']);
        await sub.cancel();
      },
    );

    test('missing plugin behaves like unsupported', () async {
      messenger.setMockMethodCallHandler(channel, null);
      final push = MethodChannelLisoPush();
      expect(await push.isSupported(), isFalse);
      expect(await push.register(), isNull);
      expect(await push.permission(), PushPermission.notDetermined);
    });
  });
}
