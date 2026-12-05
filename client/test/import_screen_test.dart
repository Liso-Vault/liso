// SPDX-License-Identifier: AGPL-3.0-only
// The import screen shows the pack importers as brand tiles, grouped by the segmented control.
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/import_export/import_sources.dart';
import 'package:liso/ui/brand_logo.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  test('importer ids map to groups, names and formats', () {
    final bw = ImportSource.from(
      'liso.import.bitwarden-csv',
      'Bitwarden (CSV)',
    );
    expect(bw.name, 'Bitwarden');
    expect(bw.format, 'CSV');
    expect(bw.group, ImportGroup.managers);
    expect(bw.logo, 'bitwarden');
    final chrome = ImportSource.from(
      'liso.import.chrome-csv',
      'Chrome / Edge / Brave (CSV)',
    );
    expect(chrome.group, ImportGroup.browsers);
    expect(chrome.logo, 'googlechrome');
    final generic = ImportSource.from('liso.import.generic-csv', 'Generic CSV');
    expect(generic.group, ImportGroup.files);
    expect(generic.format, '');
    final nord = ImportSource.from(
      'liso.import.nordpass-csv',
      'NordPass (CSV)',
    );
    expect(nord.logo, isNull);
    final unknown = ImportSource.from('acme.import.vault-json', 'Vault');
    expect(unknown.group, ImportGroup.managers);
    expect(unknown.logo, isNull);
  });

  testWidgets('every bundled brand logo parses into a non-empty path', (
    tester,
  ) async {
    for (final slug in [
      '1password',
      'apple',
      'bitwarden',
      'dashlane',
      'firefoxbrowser',
      'googlechrome',
      'keepassxc',
      'lastpass',
    ]) {
      final svg = await tester.runAsync(
        () => rootBundle.loadString('assets/brands/$slug.svg'),
      );
      expect(svg, contains('viewBox="0 0 24 24"'), reason: slug);
      final path = await tester.runAsync(() => BrandLogo.load(slug));
      expect(path, isNotNull, reason: slug);
      final b = path!.getBounds();
      expect(b.width, greaterThan(10), reason: slug);
      expect(b.right, lessThanOrEqualTo(24.01), reason: slug);
    }
  });

  test('near-black brands fall back to on-surface on dark backgrounds', () {
    const surface = Color(0xFF141414), on = Color(0xFFEEEEEE);
    expect(legibleBrandColor(const Color(0xFF000000), surface, on), on);
    expect(
      legibleBrandColor(const Color(0xFFFF7139), surface, on),
      const Color(0xFFFF7139),
    );
  });

  testWidgets('import screen renders brand tiles per group', (tester) async {
    final store = MemoryLocalStore();
    final keys = InMemorySecureKeyStore();
    await tester.runAsync(() async {
      final l = await openTestLiso(store: store, keyStore: keys);
      await l.createAccount(password: testPassword);
      await l.close();
    });
    final c = await pumpLisoApp(
      tester,
      testOverrides(
        prefs: await testPrefs({'auto_lock_seconds': 0}),
        store: store,
        keyStore: keys,
      ),
    );
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
    c.read(routerProvider).go('/settings/import');
    await settle(tester, rounds: 6);
    expect(tester.takeException(), isNull);

    expect(find.byKey(const Key('import.auto_detect')), findsOneWidget);
    expect(find.byKey(const Key('import.restore_backup')), findsOneWidget);
    expect(find.byKey(const Key('import.migrate_v1')), findsOneWidget);
    // Password managers are the default group.
    expect(
      find.byKey(const Key('import.liso.import.bitwarden-csv')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('import.liso.import.nordpass-csv')),
      findsOneWidget,
    );
    // Dashlane's five CSV importers read one zip and show as one tile.
    expect(
      find.byKey(const Key('import.liso.import.dashlane-csv')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('import.liso.import.dashlane-notes-csv')),
      findsNothing,
    );
    expect(
      find.byKey(const Key('import.liso.import.chrome-csv')),
      findsNothing,
    );
    expect(find.byType(BrandLogo), findsWidgets);

    await tapKey(tester, 'segment.${ImportGroup.browsers}');
    expect(
      find.byKey(const Key('import.liso.import.chrome-csv')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('import.liso.import.firefox-csv')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('import.liso.import.bitwarden-csv')),
      findsNothing,
    );

    await tapKey(tester, 'segment.${ImportGroup.files}');
    expect(
      find.byKey(const Key('import.liso.import.generic-csv')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
