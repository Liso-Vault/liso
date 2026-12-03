// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/packs_cache.dart';
import 'package:liso/core/packs_loader.dart';
import 'package:liso/features/packs/blueprint_applier.dart';
import 'package:liso/features/packs/gallery_client.dart';
import 'package:liso/features/packs/pack_directory_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

class _FakeGalleryClient implements PackGalleryClient {
  _FakeGalleryClient({
    Map<String, GalleryIndex>? indexes,
    Map<String, String>? bundles,
  }) : _indexes = indexes ?? {},
       _bundles = bundles ?? {};

  final Map<String, GalleryIndex> _indexes;
  final Map<String, String> _bundles;
  final List<Uri> requestedIndexes = [];
  final List<Uri> requestedBundles = [];

  @override
  Future<GalleryIndex> fetchIndex(Uri uri) async {
    requestedIndexes.add(uri);
    final idx = _indexes[uri.toString()];
    if (idx == null) throw const FormatException('Not found');
    return idx;
  }

  @override
  Future<String> fetchPackBundle(Uri uri) async {
    requestedBundles.add(uri);
    final b = _bundles[uri.toString()];
    if (b == null) throw const FormatException('Bundle not found');
    return b;
  }
}

/// Builds a valid minimal pack bundle JSON (matching `decodePackBundle`), optionally with a domain
/// equivalence rule so we can verify PLAN §7 domain-equivalence safety handling.
String _makeCommunityPackBundle({
  String id = 'com.example.community-kit',
  String title = 'Community Starter Kit',
  bool withDomains = false,
}) {
  final files = <Map<String, String>>[
    {
      'path': 'plugin.json',
      'b64': base64Encode(
        utf8.encode(
          jsonEncode({
            r'$schema': 'https://agent-plugins.org/schemas/1.0.0/plugin.schema.json',
            'name': 'community-kit',
            'version': '1.0.0',
            'description': 'A community pack for tests.',
            'author': {'name': 'Community Author'},
            'license': 'Apache-2.0',
            'extensions': {
              'dev.liso': {'pack': 'dev.liso/pack.json', 'minAppVersion': '2.0.0'},
            },
          }),
        ),
      ),
    },
    {
      'path': 'dev.liso/pack.json',
      'b64': base64Encode(
        utf8.encode(
          jsonEncode({
            'format': 'liso.pack',
            'version': 1,
            'id': id,
            'title': title,
            'summary': 'Adds a custom community template.',
            'icon': 'extension',
            'kinds': {
              'templates': 1,
              if (withDomains) 'domains': 1,
            },
          }),
        ),
      ),
    },
    {
      'path': 'dev.liso/templates/card.json',
      'b64': base64Encode(
        utf8.encode(
          jsonEncode({
            'id': '$id.card',
            'version': 1,
            'title': 'Library Card',
            'description': 'A community library card template.',
            'icon': 'book',
            'primaryField': 'card_id',
            'fields': [
              {'key': 'card_id', 'type': 'textField', 'label': 'Card ID'},
            ],
          }),
        ),
      ),
    },
    if (withDomains)
      {
        'path': 'dev.liso/domains/local-sites.json',
        'b64': base64Encode(
          utf8.encode(
            jsonEncode({
              'id': '$id.domains',
              'version': 1,
              'equivalences': [
                {
                  'id': 'demo',
                  'owner': 'Demo Corp',
                  'domains': ['demo-portal.org', 'demo-login.org'],
                },
              ],
            }),
          ),
        ),
      },
  ];
  return jsonEncode({'files': files});
}

GalleryIndex _sampleGallery() => GalleryIndex.fromJson({
  'format': 'liso.gallery',
  'version': 1,
  'packs': [
    {
      'id': 'org.reviewed.devops',
      'plugin': 'reviewed-devops',
      'version': '1.2.0',
      'title': 'Reviewed DevOps Pack',
      'summary': 'Kubernetes and Terraform templates.',
      'icon': 'code',
      'kinds': {'templates': 3},
      'trustTier': 'reviewed',
      'author': {'name': 'Alice Dev', 'url': 'https://example.org/alice'},
      'categories': ['developer', 'templates'],
      'repository': 'https://github.com/example/reviewed-devops',
      'sha256': 'a' * 64,
      'signature': 'b' * 128,
      'license': 'Apache-2.0',
    },
    {
      'id': 'com.community.regional-banks',
      'plugin': 'regional-banks',
      'version': '0.9.0',
      'title': 'Regional Domains Pack',
      'summary': 'Community domain equivalences for regional portals.',
      'icon': 'globe',
      'kinds': {'domains': 1},
      'trustTier': 'community',
      'author': 'Bob Community',
      'categories': ['domains', 'regional'],
      'repository': 'https://github.com/example/regional-banks',
      'bundleUrl': 'https://packs.example.com/regional-banks.json',
      'license': 'MIT',
    },
  ],
});

Future<void> _pumpPackDirectory(
  WidgetTester tester, {
  required PackGalleryClient client,
  String galleryUrl = defaultPackGalleryUrl,
  PackRegistry? registry,
}) async {
  await tester.binding.setSurfaceSize(const Size(640, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final prefs = await testPrefs();
  await initLocalization(quiet: true);
  final packs = registry ?? bundledPacks();
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: ProviderScope(
          overrides: [
            prefsProvider.overrideWithValue(prefs),
            packsProvider.overrideWithValue(packs),
          ],
          child: Builder(
            builder: (context) => MaterialApp(
              localizationsDelegates: context.l10nDelegates,
              supportedLocales: supportedLocales,
              locale: context.l10nLocale,
              home: PackDirectoryScreen(
                galleryUrl: galleryUrl,
                galleryClient: client,
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 15; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await settle(tester);
}

void main() {
  group('GalleryClient models & URL validation', () {
    test('parses gallery entries with trustTier, legacy trust, author, and metadata', () {
      final idx = _sampleGallery();
      expect(idx.format, 'liso.gallery');
      expect(idx.version, 1);
      expect(idx.packs, hasLength(2));

      final reviewed = idx.packs[0];
      expect(reviewed.trustTier, GalleryTrustTier.reviewed);
      expect(reviewed.author, 'Alice Dev');
      expect(reviewed.categories, ['developer', 'templates']);
      expect(reviewed.sha256, 'a' * 64);
      expect(reviewed.signature, 'b' * 128);
      expect(reviewed.hasDomainRules, isFalse);

      final community = idx.packs[1];
      expect(community.trustTier, GalleryTrustTier.community);
      expect(community.author, 'Bob Community');
      expect(community.hasDomainRules, isTrue);
      expect(community.isNonFirstParty, isTrue);
    });

    test('parseSafePackUri accepts HTTPS and loopback HTTP, rejects plain HTTP and non-HTTP', () {
      expect(parseSafePackUri('https://example.com/packs.json'), isNotNull);
      expect(parseSafePackUri('http://127.0.0.1:8080/packs.json'), isNotNull);
      expect(parseSafePackUri('http://localhost:3000/packs.json'), isNotNull);
      expect(parseSafePackUri('http://example.com/packs.json'), isNull);
      expect(parseSafePackUri('javascript:alert(1)'), isNull);
      expect(parseSafePackUri('not a url'), isNull);
    });

    test('test helper community bundle passes PackValidator', () {
      final res = PackValidator.check(
        decodePackBundle(_makeCommunityPackBundle(withDomains: true)),
        trust: PackTrust.thirdParty,
      );
      expect(res.errors.map((e) => '${e.code}: ${e.message} (${e.file})'), isEmpty);
      expect(res.ok, isTrue);
    });

    test('buildUserSetupPackBundle exports a valid PackValidator bundle and PackRegistry.unload removes it', () {
      for (final folders in [const <String>[], const ['Work', 'Finance']]) {
        final bundle = buildUserSetupPackBundle(
          folderNames: folders,
          customTemplates: const [],
        );
        final files = decodePackBundle(jsonEncode(bundle));
        final res = PackValidator.check(files, trust: PackTrust.thirdParty);
        expect(
          res.errors.map((e) => '${e.code}: ${e.message} (${e.file})'),
          isEmpty,
        );
        expect(res.ok, isTrue);

        final reg = PackRegistry();
        final loaded = reg.loadFiles(files, trust: PackTrust.thirdParty);
        expect(reg.packs.any((p) => p.id == loaded.id), isTrue);
        expect(reg.unload(loaded.id), isTrue);
        expect(reg.packs.any((p) => p.id == loaded.id), isFalse);
      }
    });

    test('community pack cache persists across reloads and deletes cleanly', () async {
      final tmp = await Directory.systemTemp.createTemp('liso-pack-cache-');
      addTearDown(() => tmp.delete(recursive: true));
      final bundle = _makeCommunityPackBundle(
        id: 'com.example.cached',
        title: 'Cached Pack',
      );
      await saveCommunityPackBundle(
        'com.example.cached',
        bundle,
        baseDirOverride: tmp.path,
      );
      final cached = await loadCachedCommunityPackBundles(
        baseDirOverride: tmp.path,
      );
      expect(cached.keys, contains('com.example.cached'));

      await deleteCommunityPackBundle(
        'com.example.cached',
        baseDirOverride: tmp.path,
      );
      final afterDelete = await loadCachedCommunityPackBundles(
        baseDirOverride: tmp.path,
      );
      expect(afterDelete, isEmpty);
    });

    test('applyPackBlueprint creates nested folders and checklist items idempotently', () async {
      final liso = await openTestLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: testPassword);

      final bp = <String, Object?>{
        'id': 'test.kit',
        'version': 1,
        'title': 'Emergency Kit',
        'description': 'Starter folders and items',
        'icon': 'life-buoy',
        'folders': [
          {
            'name': 'Emergency',
            'children': [
              {'name': 'Accounts'},
              {'name': 'Notes'},
            ],
          },
        ],
        'items': [
          {
            'title': 'Main email',
            'template': 'liso.login',
            'folder': 'Emergency/Accounts',
            'tags': ['emergency'],
            'checklist': ['Add recovery codes', 'Verify backup email'],
          },
          {
            'title': 'Unknown template skipped',
            'template': 'nonexistent.template',
          },
        ],
      };

      final summary = summarizeBlueprint(bp);
      expect(summary.folderCount, 3);
      expect(summary.itemCount, 2);

      final res1 = await applyPackBlueprint(liso, bp);
      expect(res1.foldersCreated, 3);
      expect(res1.itemsCreated, 1);
      expect(res1.skippedItems, 1);

      final items = liso.items.list(vaultId: liso.personalVaultId);
      expect(items, hasLength(1));
      expect(items.single.item.title, 'Main email');
      expect(items.single.item.notes, contains('- [ ] Add recovery codes'));
      expect(items.single.item.folderId, isNotNull);

      // Applying again reuses existing folders cleanly without duplicating them.
      final res2 = await applyPackBlueprint(liso, bp);
      expect(res2.foldersCreated, 0);
    });
  });

  group('PackDirectoryScreen', () {
    testWidgets('shows bundled first-party packs and community gallery packs with filters', (
      tester,
    ) async {
      final client = _FakeGalleryClient(
        indexes: {defaultPackGalleryUrl: _sampleGallery()},
      );
      await _pumpPackDirectory(tester, client: client);

      expect(find.text('Core vault'), findsOneWidget);

      // Scroll down to Community Gallery section (below the bundled packs)
      await tester.scrollUntilVisible(
        find.text('Reviewed DevOps Pack'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Reviewed DevOps Pack'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Regional Domains Pack'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Regional Domains Pack'), findsOneWidget);

      // Scroll back to top to interact with filter chips
      await tester.dragUntilVisible(
        find.byKey(const Key('trust_filter_reviewed')),
        find.byType(ListView).first,
        const Offset(0, 300),
      );
      await settle(tester);

      // Filter by trust tier: Reviewed
      await tester.tap(find.byKey(const Key('trust_filter_reviewed')));
      await settle(tester);
      expect(find.text('Reviewed DevOps Pack'), findsOneWidget);
      expect(find.text('Regional Domains Pack'), findsNothing);
      expect(find.text('Core vault'), findsNothing);

      // Reset trust filter, filter by category: regional
      await tester.tap(find.byKey(const Key('trust_filter_all')));
      await settle(tester);
      await tester.ensureVisible(find.byKey(const Key('category_filter_regional')));
      await tester.tap(find.byKey(const Key('category_filter_regional')));
      await settle(tester);
      expect(find.text('Regional Domains Pack'), findsOneWidget);
      expect(find.text('Reviewed DevOps Pack'), findsNothing);

      // Reset category filter and search
      await tester.ensureVisible(find.byKey(const Key('category_filter_all')));
      await tester.tap(find.byKey(const Key('category_filter_all')));
      await settle(tester);
      await enterKey(tester, 'pack_search_field', 'Kubernetes');
      await settle(tester);
      expect(find.text('Reviewed DevOps Pack'), findsOneWidget);
      expect(find.text('Regional Domains Pack'), findsNothing);
    });

    testWidgets('requires explicit acknowledgment for non-first-party domain equivalences', (
      tester,
    ) async {
      final client = _FakeGalleryClient(
        indexes: {defaultPackGalleryUrl: _sampleGallery()},
        bundles: {
          'https://packs.example.com/regional-banks.json': _makeCommunityPackBundle(
            id: 'com.community.regional-banks',
            title: 'Regional Domains Pack',
            withDomains: true,
          ),
        },
      );
      await _pumpPackDirectory(tester, client: client);

      await tester.scrollUntilVisible(
        find.byKey(const Key('preview_pack_com.community.regional-banks')),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tapKey(tester, 'preview_pack_com.community.regional-banks');

      // Warning banner must appear and install button must be disabled until checked
      expect(find.byKey(const Key('domain_equivalence_warning')), findsOneWidget);
      final installBtnFinder = find.byKey(const Key('pack_confirm_install_btn'));
      expect(tester.widget<FilledButton>(installBtnFinder).onPressed, isNull);

      // Acknowledge the domain-equivalence warning
      await tapKey(tester, 'domain_warning_ack_checkbox');
      expect(tester.widget<FilledButton>(installBtnFinder).onPressed, isNotNull);

      // Install the pack
      await tapKey(tester, 'pack_confirm_install_btn');
      expect(find.text('Installed'), findsWidgets);
    });

    testWidgets('installs a community pack by URL with validation and domain safety warning', (
      tester,
    ) async {
      const bundleUrl = 'https://packs.example.com/community-domains.json';
      final client = _FakeGalleryClient(
        indexes: {defaultPackGalleryUrl: _sampleGallery()},
        bundles: {
          bundleUrl: _makeCommunityPackBundle(
            id: 'com.example.url-domains',
            title: 'URL Domain Pack',
            withDomains: true,
          ),
        },
      );
      final freshRegistry = PackRegistry();
      await _pumpPackDirectory(
        tester,
        client: client,
        registry: freshRegistry,
      );

      await tapKey(tester, 'install_from_url_btn');
      await enterKey(tester, 'install_url_input', bundleUrl);
      await tapKey(tester, 'install_url_preview');

      expect(find.text('URL Domain Pack'), findsOneWidget);
      expect(find.byKey(const Key('domain_equivalence_warning')), findsOneWidget);

      await tapKey(tester, 'domain_warning_ack_checkbox');
      await tapKey(tester, 'pack_confirm_install_btn');

      expect(
        freshRegistry.packs.any(
          (p) =>
              p.id == 'com.example.url-domains' &&
              p.trust == PackTrust.thirdParty,
        ),
        isTrue,
      );
    });

    testWidgets('handles gallery load errors gracefully and supports switching gallery source', (
      tester,
    ) async {
      const customUrl = 'https://custom.example.com/packs.json';
      final client = _FakeGalleryClient(
        indexes: {customUrl: _sampleGallery()},
      );
      await _pumpPackDirectory(tester, client: client);

      // Default URL fails -> bundled packs still visible, error card shown below
      expect(find.text('Core vault'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Could not load the pack gallery.'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Could not load the pack gallery.'), findsOneWidget);

      // Switch gallery source to customUrl
      await tapKey(tester, 'gallery_source_btn');
      await enterKey(tester, 'gallery_source_input', customUrl);
      await tapKey(tester, 'gallery_source_save');

      await tester.scrollUntilVisible(
        find.text('Reviewed DevOps Pack'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Reviewed DevOps Pack'), findsOneWidget);
      expect(client.requestedIndexes.last.toString(), customUrl);
    });
  });
}
