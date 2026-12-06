// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/crypto_features.dart';
import 'package:liso/core/packs_loader.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('crypto features are off on iOS and macOS only', () {
    for (final p in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = p;
      final apple = p == TargetPlatform.iOS || p == TargetPlatform.macOS;
      expect(cryptoFeaturesAvailable, !apple, reason: '$p');
    }
  });

  test('crypto template ids', () {
    expect(isCryptoTemplateId('liso.crypto-wallet'), isTrue);
    expect(isCryptoTemplateId('liso.v1.cryptoWallet'), isTrue);
    expect(isCryptoTemplateId('liso.web3.hardware-wallet'), isTrue);
    expect(isCryptoTemplateId('liso.web3.trusted-address'), isTrue);
    expect(isCryptoTemplateId('liso.login'), isFalse);
    expect(isCryptoTemplateId('liso.secure-note'), isFalse);
  });

  test('the Web3 vault kit is not loaded when disabled (Apple builds)', () async {
    final packs = await loadBundledPacks(
      disabled: {web3KitPackId},
      loadCachedCommunity: false,
    );
    expect(packs.packs.map((p) => p.id), isNot(contains(web3KitPackId)));
    expect(
      packs.templates.where((t) => t.id.startsWith('liso.web3.')),
      isEmpty,
    );
    // Core crypto templates stay loaded so existing (e.g. migrated v1) items still render.
    expect(packs.templates.map((t) => t.id), contains('liso.crypto-wallet'));
  });
}
