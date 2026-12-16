// SPDX-License-Identifier: AGPL-3.0-only
// Deferred recovery phrase backup: Stage 0 setup card -> Stage 1 amber banner when items exist
// -> instant in-session backup or post-restart rotation backup with 3-word chip confirmation.
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/unlock/unlock_screen.dart';
import 'package:liso/features/vault/vault_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

Future<void> _confirmThreeWordChips(
  WidgetTester tester,
  List<String> words,
) async {
  // Find the 3 word number headings in order and tap the matching word chip for each.
  for (var i = 0; i < 3; i++) {
    // A phrase can repeat a word; count each distinct word once.
    final matchingChip = words
        .toSet()
        .map((w) => find.byKey(Key('backup.choice.$i.$w')))
        .where((f) => f.evaluate().isNotEmpty)
        .toList();
    // Pick the exact word whose index matches the heading for slot i.
    final headingTexts = tester
        .widgetList<Text>(find.byType(Text))
        .map((w) => w.data ?? '')
        .where((s) => RegExp(r'Word #\d+').hasMatch(s))
        .toList();
    final n = int.parse(
      RegExp(r'\d+').firstMatch(headingTexts[i])!.group(0)!,
    );
    final correctKey = Key('backup.choice.$i.${words[n - 1]}');
    expect(find.byKey(correctKey), findsOneWidget);
    expect(matchingChip.length, 4);
    await tapKey(tester, 'backup.choice.$i.${words[n - 1]}');
  }
  await tapKey(tester, 'backup.confirm_submit');
  await settle(tester, rounds: 10);
}

void main() {
  testWidgets(
    'in-session deferred backup uses session phrase and clears the pending flag',
    (tester) async {
      final prefs = await testPrefs({'auto_lock_seconds': 0});
      final c = await pumpLisoApp(tester, testOverrides(prefs: prefs));

      await tapKey(tester, 'welcome.create');
      await tapKey(tester, 'server.localOnly');
      await tapKey(tester, 'server.continue');
      await tapKey(tester, 'fast_start.screen_lock');
      await settle(tester, rounds: 20);

      expect(find.byType(VaultScreen), findsOneWidget);
      final liso = c.read(lisoProvider).requireValue;
      final words = c.read(sessionBackupPhraseProvider)!.split(' ');
      expect(words, hasLength(24));

      // Save an item so Stage 1 amber banner appears.
      await tester.runAsync(
        () => liso.items.create(
          vaultId: liso.personalVaultId,
          templateId: 'liso.login',
          title: 'GitHub',
          values: const {'username': 'alice'},
        ),
      );
      c.read(vaultRevisionProvider.notifier).bump();
      await settle(tester, rounds: 6);

      final banner = find.byKey(const Key('phrase_unconfirmed_banner'));
      expect(banner, findsOneWidget);

      await tester.tap(banner);
      await settle(tester, rounds: 8);

      expect(find.byKey(const Key('backup.written')), findsOneWidget);
      await tapKey(tester, 'backup.written');
      await tapKey(tester, 'backup.next');
      await settle(tester, rounds: 6);

      await _confirmThreeWordChips(tester, words);

      expect(find.byType(VaultScreen), findsOneWidget);
      expect(prefs.phraseUnconfirmedFor(liso.lisoId), isFalse);
      expect(c.read(phraseUnconfirmedProvider), isFalse);
      expect(c.read(sessionBackupPhraseProvider), isNull);
      expect(banner, findsNothing);
    },
  );

  testWidgets(
    'post-restart backup rotates once, caches phrase if user backs out, and preserves screen lock',
    (tester) async {
      final prefs = await testPrefs({'auto_lock_seconds': 0});
      final keyStore = InMemorySecureKeyStore();
      final c = await pumpLisoApp(
        tester,
        testOverrides(prefs: prefs, keyStore: keyStore),
      );

      await tapKey(tester, 'welcome.create');
      await tapKey(tester, 'server.localOnly');
      await tapKey(tester, 'server.continue');
      await tapKey(tester, 'fast_start.screen_lock');
      await settle(tester, rounds: 20);

      final liso = c.read(lisoProvider).requireValue;
      await tester.runAsync(
        () => liso.items.create(
          vaultId: liso.personalVaultId,
          templateId: 'liso.login',
          title: 'GitHub',
          values: const {'username': 'alice'},
        ),
      );
      // Lock & unlock to simulate a restart (sessionBackupPhraseProvider becomes null).
      await tester.runAsync(liso.lock);
      await settle(tester, rounds: 20);
      // Locking during a session doesn't auto-prompt (see auto_lock_prompt_test.dart), so the
      // user unlocks with Screen Lock themselves.
      expect(find.byType(UnlockScreen), findsOneWidget);
      await tapKey(tester, 'unlock.biometric');
      await settle(tester, rounds: 10);
      expect(c.read(lisoStateProvider), LisoState.unlocked);
      expect(c.read(sessionBackupPhraseProvider), isNull);

      // Tap Stage 1 banner -> rotates once and caches in sessionBackupPhraseProvider.
      await tapKey(tester, 'phrase_unconfirmed_banner');
      await settle(tester, rounds: 15);
      final rotatedPhrase = c.read(sessionBackupPhraseProvider);
      expect(rotatedPhrase, isNotNull);
      expect(liso.biometricEnabled, isTrue);

      // Back out of BackupPhraseScreen without confirming.
      await tester.pageBack();
      await settle(tester, rounds: 6);
      expect(prefs.phraseUnconfirmedFor(liso.lisoId), isTrue);

      // Re-open backup: must reuse the exact same rotated phrase without rotating again.
      await tapKey(tester, 'phrase_unconfirmed_banner');
      await settle(tester, rounds: 10);
      expect(c.read(sessionBackupPhraseProvider), rotatedPhrase);

      await tapKey(tester, 'backup.written');
      await tapKey(tester, 'backup.next');
      await settle(tester, rounds: 6);
      await _confirmThreeWordChips(tester, rotatedPhrase!.split(' '));
      expect(prefs.phraseUnconfirmedFor(liso.lisoId), isFalse);
      expect(liso.biometricEnabled, isTrue);
    },
  );

  testWidgets(
    'adding master password from setup card rejects weak passwords and preserves screen lock',
    (tester) async {
      final prefs = await testPrefs({'auto_lock_seconds': 0});
      final c = await pumpLisoApp(tester, testOverrides(prefs: prefs));

      await tapKey(tester, 'welcome.create');
      await tapKey(tester, 'server.localOnly');
      await tapKey(tester, 'server.continue');
      await tapKey(tester, 'fast_start.screen_lock');
      await settle(tester, rounds: 20);

      final liso = c.read(lisoProvider).requireValue;
      expect(liso.hasPassword, isFalse);
      expect(liso.biometricEnabled, isTrue);

      await tapKey(tester, 'vault_setup.add_password');
      await settle(tester, rounds: 6);

      // Weak password must be rejected by zxcvbn validator.
      await enterKey(tester, 'set_password.password', '12345678');
      await enterKey(tester, 'set_password.confirm', '12345678');
      await tapKey(tester, 'set_password.save');
      await settle(tester, rounds: 4);
      expect(find.text(t('password_too_weak')), findsOneWidget);
      expect(liso.hasPassword, isFalse);

      // Strong passphrase succeeds and preserves Screen Lock.
      await enterKey(tester, 'set_password.password', testPassword);
      await enterKey(tester, 'set_password.confirm', testPassword);
      await tapKey(tester, 'set_password.save');
      await settle(tester, rounds: 20);

      expect(liso.hasPassword, isTrue);
      expect(liso.biometricEnabled, isTrue);
    },
  );

  testWidgets(
    'passwordless unlock with no usable local method shows recovery callout instead of dead password field',
    (tester) async {
      final prefs = await testPrefs({'auto_lock_seconds': 0});
      final keyStore = InMemorySecureKeyStore();
      final c = await pumpLisoApp(
        tester,
        testOverrides(prefs: prefs, keyStore: keyStore),
      );

      await tapKey(tester, 'welcome.create');
      await tapKey(tester, 'server.localOnly');
      await tapKey(tester, 'server.continue');
      await tapKey(tester, 'fast_start.screen_lock');
      await settle(tester, rounds: 20);

      final liso = c.read(lisoProvider).requireValue;
      // Simulate all local unlock slots disappearing (e.g., OS keystore reset / 5 wrong PINs).
      await tester.runAsync(liso.disableBiometric);
      await tester.runAsync(liso.lock);
      await settle(tester, rounds: 10);

      expect(find.byType(UnlockScreen), findsOneWidget);
      expect(find.byKey(const Key('unlock.password')), findsNothing);
      expect(find.byKey(const Key('unlock.no_method')), findsOneWidget);
      expect(find.byKey(const Key('unlock.recover')), findsOneWidget);
    },
  );
}
