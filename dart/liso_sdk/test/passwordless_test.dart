// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart'
    show DevicePlatform, SlotType;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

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
      platform: DevicePlatform.ios,
    );
  });

  tearDown(() => liso.close());

  Future<void> restart() async {
    await liso.close();
    liso = await openLiso(
      store: store,
      keyStore: keyStore,
      clock: clock,
      platform: DevicePlatform.ios,
    );
  }

  test('passwordless account creates recovery-only bundle and unlocks with screen lock past 14 days', () async {
    final phrase = await liso.createAccount();
    expect(Liso.validateRecoveryPhrase(phrase), isTrue);
    expect(liso.hasPassword, isFalse);
    expect(liso.account!.info.bundle.slots.map((s) => s.type), [
      SlotType.recovery,
    ]);
    expect(liso.hasLocalUnlockMethod, isFalse);

    await liso.enableBiometric(allowDeviceCredential: true);
    expect(liso.hasLocalUnlockMethod, isTrue);
    expect(liso.biometricAllowsDeviceCredential, isTrue);
    expect(liso.quickUnlockNeedsPassword, isFalse);

    // Advance 30 days: passwordless accounts must not expire quick unlock.
    clock.advance(const Duration(days: 30));
    await restart();
    expect(liso.state, LisoState.locked);
    expect(liso.hasPassword, isFalse);
    expect(liso.quickUnlockNeedsPassword, isFalse);
    expect(liso.biometricUsable, isTrue);

    expect(await liso.unlockWithBiometric(), isTrue);
    expect(liso.isUnlocked, isTrue);
  });

  test('initial recovery phrase rotation with preserveQuickUnlock keeps screen lock active', () async {
    await liso.createAccount();
    await liso.enableBiometric(allowDeviceCredential: true);

    final newPhrase = await liso.rotateRecoveryPhrase(
      preserveQuickUnlock: true,
    );
    expect(Liso.validateRecoveryPhrase(newPhrase), isTrue);
    expect(await liso.verifyRecoveryPhrase(newPhrase), isTrue);
    expect(liso.biometricEnabled, isTrue);
    expect(liso.biometricAllowsDeviceCredential, isTrue);

    await liso.lock();
    expect(await liso.unlockWithBiometric(), isTrue);
  });

  test('adding first master password preserves quick unlock and activates 14-day freshness; changing it later wipes quick unlock', () async {
    await liso.createAccount();
    await liso.enableBiometric(allowDeviceCredential: true);
    expect(liso.hasPassword, isFalse);

    // First-time master password addition: preserves existing screen lock.
    await liso.changePassword('correct horse battery staple');
    expect(liso.hasPassword, isTrue);
    expect(liso.biometricEnabled, isTrue);
    expect(liso.quickUnlockNeedsPassword, isFalse);

    // 14-day freshness now applies because a master password exists.
    clock.advance(const Duration(days: 15));
    expect(liso.quickUnlockNeedsPassword, isTrue);
    expect(liso.biometricUsable, isFalse);

    // Unlocking with the new password refreshes the 14-day window.
    await liso.lock();
    await liso.unlockWithPassword('correct horse battery staple');
    expect(liso.quickUnlockNeedsPassword, isFalse);
    expect(liso.biometricUsable, isTrue);

    // Changing an *existing* master password still wipes quick-unlock slots (SPEC §4.5).
    await liso.changePassword('new correct horse battery');
    expect(liso.biometricEnabled, isFalse);
    expect(liso.hasLocalUnlockMethod, isFalse);
  });
}
