// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart' show DevicePlatform;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

const _password = 'correct horse';
const _pin = '482915';

void main() {
  late MemoryLocalStore store;
  late InMemorySecureKeyStore keyStore;
  late FakeClock clock;
  late Liso liso;

  setUp(() async {
    store = MemoryLocalStore();
    keyStore = InMemorySecureKeyStore();
    clock = FakeClock();
    liso = await openLiso(
      store: store,
      keyStore: keyStore,
      clock: clock,
      platform: DevicePlatform.ios, // hardware-backed store: 6-digit PINs
    );
    await liso.createAccount(password: _password);
  });

  tearDown(() => liso.close());

  /// Locks, closes and reopens on the same stores (an app restart).
  Future<void> restart() async {
    await liso.close();
    liso = await openLiso(
      store: store,
      keyStore: keyStore,
      clock: clock,
      platform: DevicePlatform.ios, // hardware-backed store: 6-digit PINs
    );
  }

  group('PinPolicy', () {
    test('accepts 6-12 digits that are not trivial', () {
      expect(PinPolicy.check('482915'), isNull);
      expect(PinPolicy.check('482915730261'), isNull);
    });
    test('rejects short, long, non-digit and trivial PINs', () {
      expect(PinPolicy.check('1234'), PinProblem.tooShort);
      expect(PinPolicy.check('48291'), PinProblem.tooShort);
      expect(PinPolicy.check('4829157302619'), PinProblem.tooLong);
      expect(PinPolicy.check('48291a'), PinProblem.notDigits);
      expect(PinPolicy.check('48 915'), PinProblem.notDigits);
      expect(PinPolicy.check('000000'), PinProblem.tooSimple);
      expect(PinPolicy.check('123456'), PinProblem.tooSimple);
      expect(PinPolicy.check('654321'), PinProblem.tooSimple);
      expect(PinPolicy.check('890123'), PinProblem.tooSimple);
    });
  });

  test('enable, lock, unlock with the PIN, survive a restart', () async {
    expect(liso.pinEnabled, isFalse);
    expect(liso.pinAttemptsLeft, isNull);
    expect(
      liso.quickUnlockNeedsPassword,
      isFalse,
    ); // the password was just used
    await liso.enablePin(_pin);
    expect(liso.pinEnabled, isTrue);
    expect(liso.pinAttemptsLeft, PinPolicy.maxAttempts);
    // The slot lives in the secure store only, never in the local store.
    expect(keyStore.plainKeys, contains('liso.quick.pin.${liso.accountId}'));
    // No JSON key mentions the PIN (base64 key material can contain the letters by chance).
    expect(
      await store.getMeta(StoredAccount.metaKey),
      isNot(matches(RegExp(r'"[a-z_]*pin[a-z_]*"\s*:'))),
    );

    await restart();
    expect(liso.state, LisoState.locked);
    expect(liso.pinEnabled, isTrue);
    expect(liso.pinUsable, isTrue);
    expect(await liso.unlockWithPin(_pin), isTrue);
    expect(liso.isUnlocked, isTrue);
  });

  test('enablePin needs an unlocked vault and a valid PIN', () async {
    await expectLater(
      liso.enablePin('123456'),
      throwsA(
        isA<LisoInvalidPinException>().having(
          (e) => e.problem,
          'problem',
          PinProblem.tooSimple,
        ),
      ),
    );
    await liso.lock();
    await expectLater(
      liso.enablePin(_pin),
      throwsA(isA<LisoLockedException>()),
    );
  });

  test('wrong PINs count down; success resets the counter', () async {
    await liso.enablePin(_pin);
    await liso.lock();
    await expectLater(
      liso.unlockWithPin('000001'),
      throwsA(isA<LisoPinException>().having((e) => e.attemptsLeft, 'left', 4)),
    );
    await expectLater(
      liso.unlockWithPin('000002'),
      throwsA(isA<LisoPinException>().having((e) => e.attemptsLeft, 'left', 3)),
    );
    expect(liso.pinAttemptsLeft, 3);
    // The counter is persisted: a restart does not reset it.
    await restart();
    expect(liso.pinAttemptsLeft, 3);
    expect(await liso.unlockWithPin(_pin), isTrue);
    expect(liso.pinAttemptsLeft, PinPolicy.maxAttempts);
  });

  test('5 wrong PINs delete the slot; the password still works', () async {
    await liso.enablePin(_pin);
    await liso.lock();
    for (var i = 1; i <= PinPolicy.maxAttempts; i++) {
      await expectLater(
        liso.unlockWithPin('00000$i'),
        throwsA(
          isA<LisoPinException>().having(
            (e) => e.attemptsLeft,
            'left',
            PinPolicy.maxAttempts - i,
          ),
        ),
      );
    }
    expect(liso.pinEnabled, isFalse);
    expect(
      keyStore.plainKeys.where((k) => k.startsWith('liso.quick.pin')),
      isEmpty,
    );
    expect(await liso.unlockWithPin(_pin), isFalse);
    expect(liso.isUnlocked, isFalse);
    await liso.unlockWithPassword(_password);
    expect(liso.isUnlocked, isTrue);
  });

  test('a counter left at the limit by an interrupted attempt deletes the slot', () async {
    await liso.enablePin(_pin);
    await liso.lock();
    // Simulates a process killed after the 5th increment but before the delete.
    await keyStore.write(
      'liso.quick.pin_fail.${liso.accountId}',
      Uint8List.fromList([0, 0, 0, PinPolicy.maxAttempts]),
    );
    await expectLater(
      liso.unlockWithPin(_pin),
      throwsA(
        isA<LisoPinException>().having((e) => e.slotDeleted, 'deleted', isTrue),
      ),
    );
    expect(liso.pinEnabled, isFalse);
  });

  test(
    'PIN and device-passcode unlock need the password after 14 days',
    () async {
      await liso.enablePin(_pin);
      await liso.enableBiometric(allowDeviceCredential: true);
      expect(liso.biometricAllowsDeviceCredential, isTrue);
      await liso.lock();
      clock.advance(const Duration(days: 13));
      expect(liso.quickUnlockNeedsPassword, isFalse);
      expect(await liso.unlockWithPin(_pin), isTrue);
      await liso.lock();
      clock.advance(const Duration(days: 2));
      expect(liso.quickUnlockNeedsPassword, isTrue);
      expect(liso.pinUsable, isFalse);
      expect(liso.biometricUsable, isFalse);
      expect(await liso.unlockWithPin(_pin), isFalse);
      expect(await liso.unlockWithBiometric(), isFalse);
      expect(
        liso.pinAttemptsLeft,
        PinPolicy.maxAttempts,
      ); // a refused stale try is not counted
      await liso.unlockWithPassword(_password);
      expect(liso.quickUnlockNeedsPassword, isFalse);
      await liso.lock();
      expect(await liso.unlockWithPin(_pin), isTrue);
    },
  );

  test(
    'the interval is per device, survives a restart and rejects odd values',
    () async {
      expect(liso.quickUnlockFreshness, PinPolicy.freshness);
      await liso.enablePin(_pin);
      await liso.setQuickUnlockFreshness(const Duration(days: 30));
      await restart();
      expect(liso.quickUnlockFreshness, const Duration(days: 30));
      clock.advance(const Duration(days: 20));
      expect(liso.quickUnlockNeedsPassword, isFalse);
      expect(await liso.unlockWithPin(_pin), isTrue);
      await liso.setQuickUnlockFreshness(const Duration(days: 7));
      await liso.lock();
      // 20 days since the password: past the new 7-day interval.
      expect(liso.quickUnlockNeedsPassword, isTrue);
      expect(await liso.unlockWithPin(_pin), isFalse);
      await liso.unlockWithPassword(_password);
      expect(
        () => liso.setQuickUnlockFreshness(const Duration(days: 365)),
        throwsArgumentError,
      );
      expect(liso.quickUnlockFreshness, const Duration(days: 7));
    },
  );

  test('a tampered interval falls back to the default', () async {
    await liso.enablePin(_pin);
    final key = keyStore.plainKeys
        .firstWhere((k) => k.startsWith('liso.quick.pw_at.'))
        .replaceFirst('pw_at', 'fresh_days');
    await keyStore.write(
      key,
      (ByteData(4)..setUint32(0, 9999)).buffer.asUint8List(),
    );
    await restart();
    expect(liso.quickUnlockFreshness, PinPolicy.freshness);
  });

  test('biometric-only slots are not subject to the 14-day rule', () async {
    await liso.enableBiometric();
    await liso.lock();
    clock.advance(const Duration(days: 30));
    expect(liso.biometricUsable, isTrue);
    expect(await liso.unlockWithBiometric(), isTrue);
  });

  test('toggling the device passcode re-creates the biometric item', () async {
    await liso.enableBiometric();
    final k = 'liso.bkek.${liso.accountId}';
    expect(keyStore.biometricKeys, [k]);
    await liso.setBiometricDeviceCredential(true);
    expect(keyStore.biometricKeys, ['$k#dc']);
    expect(await liso.verifyBiometric(), isTrue);
    await liso.setBiometricDeviceCredential(false);
    expect(keyStore.biometricKeys, [k]);
    expect(liso.biometricAllowsDeviceCredential, isFalse);
    await liso.disableBiometric();
    expect(keyStore.biometricKeys, isEmpty);
  });

  test(
    'verifyPin re-authenticates without changing state and counts failures',
    () async {
      await liso.enablePin(_pin);
      expect(await liso.verifyPin(_pin), isTrue);
      await expectLater(
        liso.verifyPin('000001'),
        throwsA(isA<LisoPinException>()),
      );
      expect(liso.pinAttemptsLeft, 4);
      expect(await liso.verifyPin(_pin), isTrue);
      expect(liso.pinAttemptsLeft, PinPolicy.maxAttempts);
      expect(liso.isUnlocked, isTrue);
    },
  );

  test('a password change wipes the PIN and biometric items', () async {
    await liso.enablePin(_pin);
    await liso.enableBiometric(allowDeviceCredential: true);
    expect(liso.quickUnlockConfigured, isTrue);
    await liso.changePassword('a new password');
    expect(liso.quickUnlockConfigured, isFalse);
    expect(liso.pinEnabled, isFalse);
    expect(liso.biometricEnabled, isFalse);
    expect(keyStore.biometricKeys, isEmpty);
    expect(
      keyStore.plainKeys.where((k) => k.startsWith('liso.quick.pin')),
      isEmpty,
    );
    expect(
      liso.quickUnlockNeedsPassword,
      isFalse,
    ); // the password was just used
    await liso.lock();
    expect(await liso.unlockWithPin(_pin), isFalse);
    expect(await liso.unlockWithBiometric(), isFalse);
  });

  test('a recovery-phrase rotation wipes the PIN', () async {
    await liso.enablePin(_pin);
    await liso.rotateRecoveryPhrase();
    expect(liso.pinEnabled, isFalse);
    await liso.lock();
    expect(await liso.unlockWithPin(_pin), isFalse);
  });

  test('software secure stores need 8-digit PINs', () async {
    await liso.close();
    liso = await openLiso(
      store: MemoryLocalStore(),
      keyStore: InMemorySecureKeyStore(),
      clock: clock,
    ); // the CLI's file store
    await liso.createAccount(password: _password);
    expect(liso.pinStoreIsSoftware, isTrue);
    expect(liso.pinMinLength, PinPolicy.minLengthSoftwareStore);
    await expectLater(
      liso.enablePin(_pin),
      throwsA(
        isA<LisoInvalidPinException>().having(
          (e) => e.problem,
          'problem',
          PinProblem.tooShort,
        ),
      ),
    );
    await liso.enablePin('48291573');
    expect(liso.pinEnabled, isTrue);
    expect(PinPolicy.check('482915', min: 8), PinProblem.tooShort);
  });

  test('hardware-backed stores accept 6-digit PINs', () async {
    expect(liso.pinStoreIsSoftware, isFalse);
    expect(liso.pinMinLength, PinPolicy.minLength);
    await liso.enablePin(_pin);
    expect(liso.pinEnabled, isTrue);
  });

  test('disablePin removes the slot', () async {
    await liso.enablePin(_pin);
    await liso.disablePin();
    expect(liso.pinEnabled, isFalse);
    await liso.lock();
    expect(await liso.unlockWithPin(_pin), isFalse);
  });

  test(
    'sign-out wipes the PIN slot, counter, freshness and biometric items',
    () async {
      await liso.enablePin(_pin);
      await liso.enableBiometric(allowDeviceCredential: true);
      await liso.setQuickUnlockFreshness(const Duration(days: 30));
      await liso.lock();
      await expectLater(
        liso.unlockWithPin('000001'),
        throwsA(isA<LisoPinException>()),
      );
      await liso.signOut();
      expect(
        keyStore.plainKeys.where((k) => k.startsWith('liso.quick.')),
        isEmpty,
      );
      expect(keyStore.biometricKeys, isEmpty);
      expect(liso.pinEnabled, isFalse);
    },
  );
}
