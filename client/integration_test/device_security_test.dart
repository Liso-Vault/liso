// Signed-build device checks for the security self-audit (K1c, K2, L3). Run against a signed
// release build so the real entitlements and the Data Protection keychain are in play:
//
//   flutter drive --release --driver=test_driver/integration_test.dart \
//     --target=integration_test/device_security_test.dart \
//     --dart-define-from-file=dart_defines/liso.release.json
//
// It writes only throwaway keychain items (deleted at the end) and overwrites the clipboard.
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:liso/core/key_store.dart';
import 'package:liso/core/secure_platform.dart';

Uint8List _random(int n) {
  final r = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

Future<String?> _clipboardText() async =>
    (await Clipboard.getData(Clipboard.kTextPlain))?.text;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final store = PlatformKeyStore(
    promptTitle: () => 'Liso device test',
    promptCancel: () => 'Cancel',
  );
  final suffix = DateTime.now().microsecondsSinceEpoch;

  test('runs as a release build on a supported platform', () {
    // macOS switches to the Data Protection keychain only in release builds; iOS and Android
    // use the same keychain options in every mode (and simulators cannot run release).
    if (Platform.isMacOS) {
      expect(kReleaseMode, isTrue, reason: 'run with --release to test the signed keychain path');
    }
    expect(Platform.isMacOS || Platform.isIOS || Platform.isAndroid, isTrue);
  });

  test('K2: device seed round-trips through the device-only keychain', () async {
    final key = 'liso_device_test_seed_$suffix';
    final value = _random(65);
    await store.write(key, value);
    expect(await store.read(key), value);
    await store.delete(key);
    expect(await store.read(key), isNull);
  });

  test('K1c: the biometric slot can be created and removed', () async {
    final supported = await store.supportsBiometric;
    debugPrint('LISO_DEVICE_TEST biometric_supported=$supported');
    if (!supported) {
      markTestSkipped('no enrolled biometrics on this machine');
      return;
    }
    final key = 'liso_device_test_bkek_$suffix';
    // Creating the access-controlled item needs the keychain entitlement but no prompt;
    // reading it back shows the Touch ID prompt (touch the sensor when it appears).
    final value = _random(32);
    await store.writeBiometric(key, value);
    debugPrint('LISO_DEVICE_TEST touch_id_prompt=showing');
    final read = await store.readBiometric(key, reason: 'Liso device test: touch to pass');
    await store.deleteBiometric(key);
    expect(read, value, reason: 'prompt cancelled or the biometric slot failed');
  });

  test('L3: sensitive copy clears only while it is still ours', () async {
    final first = await SecurePlatform.copySensitive('liso-device-test-A');
    expect(first, isNotNull, reason: 'native clipboard helper missing');
    expect(await _clipboardText(), 'liso-device-test-A');
    expect(await SecurePlatform.clearIfOurs(first!), isTrue);
    expect(await _clipboardText(), anyOf(isNull, isEmpty));

    final second = await SecurePlatform.copySensitive('liso-device-test-B');
    await Clipboard.setData(const ClipboardData(text: 'liso-device-test-user-copy'));
    expect(await SecurePlatform.clearIfOurs(second!), isFalse);
    expect(await _clipboardText(), 'liso-device-test-user-copy');

    // Left on the clipboard so the runner can check the concealed/transient pasteboard types.
    await SecurePlatform.copySensitive('liso-device-test-concealed');
  });
}
