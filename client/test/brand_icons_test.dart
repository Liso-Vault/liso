// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso/features/settings/appearance_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/ui/brand_catalog.dart';
import 'package:liso/ui/brand_logo.dart';
import 'package:liso/ui/favicon_service.dart';
import 'package:liso/ui/icon_picker.dart';
import 'package:liso/ui/icons.dart';
import 'package:liso/ui/semantic_icons.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

void main() {
  final catalogJson = File('assets/brands/catalog.json').readAsStringSync();
  final packs = bundledPacks();

  setUp(() {
    BrandCatalog.instance
      ..resetForTest()
      ..loadFromJsonString(catalogJson);
  });

  group('BrandCatalog (Tier 1)', () {
    test('loads curated catalog and matches subdomains + equivalences', () {
      expect(BrandCatalog.instance.all.length, greaterThan(500));

      expect(
        BrandCatalog.instance
            .resolve(urls: ['https://idmsa.apple.com/auth'], packs: packs)
            ?.slug,
        'apple',
      );
      expect(
        BrandCatalog.instance
            .resolve(urls: ['https://m.facebook.com'], packs: packs)
            ?.slug,
        'facebook',
      );
      expect(
        BrandCatalog.instance
            .resolve(urls: ['https://myaccount.google.com'], packs: packs)
            ?.slug,
        'google',
      );
      expect(
        BrandCatalog.instance
            .resolve(urls: ['https://forum.snapcraft.io'], packs: packs)
            ?.slug,
        'snapcraft',
      );
      expect(
        BrandCatalog.instance
            .resolve(urls: ['https://transferwise.com'], packs: packs)
            ?.slug,
        'wise',
      );
      expect(
        BrandCatalog.instance
            .resolve(urls: ['https://ads.tiktok.com'], packs: packs)
            ?.slug,
        'tiktok',
      );
    });

    test('matches URL-less items by issuer or title without (Alt - ...) false hits', () {
      expect(
        BrandCatalog.instance
            .resolve(title: 'Cloudflare API Token', packs: packs)
            ?.slug,
        'cloudflare',
      );
      expect(
        BrandCatalog.instance
            .resolve(title: 'Personal', issuer: 'GitHub', packs: packs)
            ?.slug,
        'github',
      );
      // Trailing conflict tag "(Alt - Apple)" must not falsely trigger Apple.
      expect(
        BrandCatalog.instance.resolve(
          title: 'Local NAS (Alt - Apple)',
          packs: packs,
        ),
        isNull,
      );
    });

    test('respects brand: and icon: overrides', () {
      expect(
        BrandCatalog.instance
            .resolve(
              overrideIcon: 'brand:github',
              urls: ['https://google.com'],
              packs: packs,
            )
            ?.slug,
        'github',
      );
      expect(
        BrandCatalog.instance.resolve(
          overrideIcon: 'icon:bank',
          urls: ['https://github.com'],
          packs: packs,
        ),
        isNull,
      );
    });
  });

  group('SemanticIcons (Tier 2)', () {
    test('resolves templates, folders, and keywords without letter monograms', () {
      expect(
        SemanticIcons.resolve(
          template: packs.template('liso.ssh-key'),
          title: 'Prod Box',
        ).id,
        'terminal',
      );
      expect(
        SemanticIcons.resolve(
          template: packs.template('liso.login'),
          title: 'BPI Online',
          folderName: 'Finance & Banking',
        ).id,
        'bank',
      );
      expect(
        SemanticIcons.resolve(
          template: packs.template('liso.login'),
          title: 'auth.starlink.com',
          urls: ['https://auth.starlink.com'],
        ).id,
        'telecom',
      );
      expect(
        SemanticIcons.resolve(
          template: packs.template('liso.login'),
          title: 'My Custom Key',
          folderName: 'Keys & Signing',
        ).id,
        'api-key',
      );
      expect(
        SemanticIcons.resolve(
          template: packs.template('liso.login'),
          title: 'Example Site',
          urls: ['https://intranet.example.com'],
        ).id,
        'globe',
      );
      expect(
        SemanticIcons.resolve(
          overrideIcon: 'icon:flight',
          template: packs.template('liso.login'),
          title: 'BPI Online',
        ).id,
        'flight',
      );
    });
  });

  group('FaviconService (Tier 3)', () {
    test('publicHost filters local, private, IP, and app schemes', () {
      expect(FaviconService.publicHost(['http://localhost:8080']), isNull);
      expect(FaviconService.publicHost(['https://192.168.1.1']), isNull);
      expect(FaviconService.publicHost(['https://nas.local']), isNull);
      expect(FaviconService.publicHost(['android://hash@com.app']), isNull);
      expect(
        FaviconService.publicHost(['https://www.auth.starlink.com/login']),
        'auth.starlink.com',
      );
    });

    test('fetches valid PNG, rejects HTML, and clears cache', () async {
      final tmp = Directory.systemTemp.createTempSync('liso_fav_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final fakePng = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);
      final client = MockClient((req) async {
        if (req.url.path.contains('good.example')) {
          return http.Response.bytes(fakePng, 200);
        }
        return http.Response('<html>not an image</html>', 200);
      });

      FaviconService.instance.configureForTest(client: client, cacheDir: tmp);
      final ok = await FaviconService.instance.fetch('good.example');
      expect(ok, isNotNull);
      expect(FaviconService.instance.peek('good.example'), equals(fakePng));

      final bad = await FaviconService.instance.fetch('bad.example');
      expect(bad, isNull);

      await FaviconService.instance.clearCache();
      expect(FaviconService.instance.hasCached('good.example'), isFalse);
    });
  });

  group('ItemAvatar widget & ItemRecord.icon persistence', () {
    testWidgets('renders BrandMark for Tier 1, semantic Icon for Tier 2, and respects override', (
      tester,
    ) async {
      final prefs = await testPrefs();
      final loginTmpl = packs.template('liso.login');

      await tester.pumpWidget(
        ProviderScope(
          overrides: testOverrides(prefs: prefs),
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ItemAvatar(
                    template: loginTmpl,
                    title: 'myaccount.google.com',
                    urls: const ['https://myaccount.google.com'],
                  ),
                  ItemAvatar(
                    template: loginTmpl,
                    title: 'auth.starlink.com',
                    urls: const ['https://auth.starlink.com'],
                  ),
                  ItemAvatar(
                    template: loginTmpl,
                    title: 'GitHub',
                    urls: const ['https://github.com'],
                    overrideIcon: 'icon:bank',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(BrandMark), findsOneWidget);
      expect(find.byIcon(Symbols.cell_tower_rounded), findsOneWidget);
      expect(find.byIcon(Symbols.account_balance_rounded), findsOneWidget);
      // Never renders single-letter monograms.
      expect(find.text('A'), findsNothing);
      expect(find.text('M'), findsNothing);
    });

    test('ItemRecord.icon persists through create, patch, and clear', () async {
      final liso = await openTestLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: testPassword);

      final created = await liso.items.create(
        templateId: 'liso.login',
        title: 'Custom Icon Item',
        icon: 'brand:github',
        values: {'username': 'alice'},
      );
      expect(created.icon, 'brand:github');

      final updated = await liso.items.save(
        liso.personalVaultId,
        patchItem(created, {'icon': 'icon:bank'}),
      );
      expect(updated.icon, 'icon:bank');

      final cleared = await liso.items.save(
        liso.personalVaultId,
        patchItem(updated, {'icon': null}),
      );
      expect(cleared.icon, isNull);
    });

    testWidgets('AppearanceScreen toggles Show Website Icons (off by default)', (
      tester,
    ) async {
      await tester.runAsync(() => initLocalization(quiet: true));
      final prefs = await testPrefs();
      expect(prefs.showWebsiteIcons, isFalse);

      await tester.pumpWidget(
        ProviderScope(
          overrides: testOverrides(prefs: prefs),
          child: const MaterialApp(home: AppearanceScreen()),
        ),
      );
      await tester.pumpAndSettle();

      final toggle = find.byKey(const Key('appearance.website_icons'));
      await tester.scrollUntilVisible(toggle, 200);
      expect(toggle, findsOneWidget);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(prefs.showWebsiteIcons, isTrue);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(prefs.showWebsiteIcons, isFalse);
    });

    testWidgets('pickItemIcon searches brands/symbols and returns selection or auto', (
      tester,
    ) async {
      await tester.runAsync(() => initLocalization(quiet: true));
      IconPickResult? picked;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  picked = await pickItemIcon(
                    context,
                    currentIcon: 'brand:apple',
                    title: 'My Item',
                    packs: packs,
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Search for github brand and pick it.
      await tester.enterText(
        find.byKey(const Key('icon_picker.search')),
        'github',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('icon_picker.brand.github')));
      await tester.pumpAndSettle();
      expect(picked, equals((icon: 'brand:github')));

      // Reopen and reset to Automatic.
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('icon_picker.auto')));
      await tester.pumpAndSettle();
      expect(picked, equals((icon: null)));
    });
  });
}
