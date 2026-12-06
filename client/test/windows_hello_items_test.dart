// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/key_store.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_windows_hello/liso_windows_hello.dart';

/// A stand-in for Windows Hello: each KeyCredential is a random 256-byte key, and its
/// "signature" is a deterministic function of key and data, as RSASSA-PKCS1-v1_5 is.
class _FakeHello {
  final Map<String, Uint8List> keys = {};
  String? failSign; // a status code to fail the next sign with
  int signs = 0;

  Uint8List _sign(Uint8List key, Uint8List data) => Uint8List.fromList([
    for (var i = 0; i < 256; i++) key[i] ^ data[i % data.length],
  ]);

  Future<Object?> handle(MethodCall call) async {
    final args = (call.arguments as Map?)?.cast<String, Object?>() ?? {};
    final name = args['name'] as String?;
    switch (call.method) {
      case 'isAvailable':
        return true;
      case 'create':
        keys[name!] = cr.randomBytes(256);
        return null;
      case 'sign':
        signs++;
        final fail = failSign;
        if (fail != null) {
          failSign = null;
          throw PlatformException(code: fail);
        }
        final key = keys[name!];
        if (key == null) throw PlatformException(code: 'not_found');
        return _sign(key, args['data']! as Uint8List);
      case 'delete':
        keys.remove(name);
        return null;
    }
    throw MissingPluginException();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(cr.ready);

  late _FakeHello hello;
  const key = 'liso.bkek.test';
  const channel = MethodChannel('liso/windows_hello');

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    hello = _FakeHello();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, hello.handle);
  });

  Future<String?> stored() =>
      const FlutterSecureStorage().read(key: '$key.whello');

  test('write then read returns the secret', () async {
    final secret = cr.randomBytes(32);
    await WindowsHelloItems.write(key, secret);
    expect(hello.keys, hasLength(1));
    expect(await stored(), isNotNull);
    expect(await WindowsHelloItems.read(key), secret);
  });

  test('no item: null without a prompt', () async {
    expect(await WindowsHelloItems.read(key), isNull);
    expect(hello.signs, 0);
  });

  test('cancelled prompt: null, item kept for a retry', () async {
    await WindowsHelloItems.write(key, cr.randomBytes(32));
    hello.failSign = 'cancelled';
    expect(await WindowsHelloItems.read(key), isNull);
    expect(await stored(), isNotNull);
    expect(await WindowsHelloItems.read(key), isNotNull);
  });

  test('Windows Hello reset (key gone): null, item deleted', () async {
    await WindowsHelloItems.write(key, cr.randomBytes(32));
    hello.keys.clear();
    expect(await WindowsHelloItems.read(key), isNull);
    expect(await stored(), isNull);
  });

  test(
    'another key (re-created credential): null, item and key deleted',
    () async {
      await WindowsHelloItems.write(key, cr.randomBytes(32));
      hello.keys.updateAll((_, _) => cr.randomBytes(256));
      expect(await WindowsHelloItems.read(key), isNull);
      expect(await stored(), isNull);
      expect(hello.keys, isEmpty);
    },
  );

  test('unexpected Windows Hello error is reported, item kept', () async {
    await WindowsHelloItems.write(key, cr.randomBytes(32));
    hello.failSign = 'error';
    await expectLater(
      WindowsHelloItems.read(key),
      throwsA(isA<WindowsHelloException>()),
    );
    expect(await stored(), isNotNull);
  });

  test('cancel at the second prompt of write: nothing left behind', () async {
    hello.failSign = 'cancelled';
    await expectLater(
      WindowsHelloItems.write(key, cr.randomBytes(32)),
      throwsA(
        isA<WindowsHelloException>().having(
          (e) => e.status,
          'status',
          WindowsHelloStatus.cancelled,
        ),
      ),
    );
    expect(hello.keys, isEmpty);
    expect(await stored(), isNull);
  });

  test('damaged item: null, deleted', () async {
    await WindowsHelloItems.write(key, cr.randomBytes(32));
    await const FlutterSecureStorage().write(key: '$key.whello', value: '%%%');
    expect(await WindowsHelloItems.read(key), isNull);
    expect(await stored(), isNull);
  });
}
