// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/autofill/autofill_bridge.dart';
import 'package:liso/features/autofill/autofill_controller.dart';
import 'package:liso/features/autofill/autofill_models.dart';
import 'package:liso/features/autofill/autofill_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

class _FakeAutofillBridge extends AutofillBridge {
  _FakeAutofillBridge({
    this.supported = true,
    this.enabled = true,
    this.openSettingsResult = true,
    List<AutofillPendingSave>? pending,
  }) : _pending = List.of(pending ?? const []);

  bool supported;
  bool enabled;
  bool openSettingsResult;
  bool openedSettings = false;
  bool cleared = false;
  List<AutofillCredential> synced = const [];
  List<AutofillPasskey> syncedPasskeys = const [];
  final List<AutofillPendingSave> _pending;

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  Future<bool> openSettings() async {
    openedSettings = true;
    return openSettingsResult;
  }

  @override
  Future<void> syncCredentials(
    List<AutofillCredential> credentials, {
    List<AutofillPasskey> passkeys = const [],
  }) async {
    synced = credentials;
    syncedPasskeys = passkeys;
  }

  @override
  Future<void> clearCredentials() async {
    cleared = true;
    synced = const [];
  }

  final List<List<String>> acks = [];

  /// Models the native queue: entries stay until acknowledged.
  @override
  Future<List<AutofillPendingSave>> peekPendingSaves() async =>
      List.of(_pending);

  @override
  Future<void> ackPendingSaves(List<String> ids) async {
    if (ids.isEmpty) return;
    acks.add(List.of(ids));
    _pending.removeWhere((p) => ids.contains(p.id));
  }

  List<AutofillPendingSave> get queued => List.unmodifiable(_pending);

  /// A save Android queued while Liso was already unlocked.
  void enqueue(AutofillPendingSave p) => _pending.add(p);
}

VaultItem _makeLogin({
  required String id,
  required String title,
  String username = '',
  String email = '',
  String password = '',
  List<String> urls = const [],
}) {
  final fields = <ItemField>[
    if (username.isNotEmpty)
      makeField(type: 'textField', id: 'username', value: username),
    if (email.isNotEmpty) makeField(type: 'email', id: 'email', value: email),
    if (password.isNotEmpty)
      makeField(
        type: 'password',
        id: 'password',
        sensitive: true,
        value: password,
      ),
    for (var i = 0; i < urls.length; i++)
      makeField(type: 'url', id: i == 0 ? 'url' : 'url_$i', value: urls[i]),
  ];
  return VaultItem(
    'v1',
    ItemRecord(
      schema: LisoRecordSchemas.item,
      id: id,
      template: const ItemTemplateRef(
        packId: 'core-vault',
        templateId: 'liso.login',
        templateVersion: 1,
      ),
      title: title,
      fields: fields,
      urls: const [],
      appIds: const [],
      tags: const [],
      folderId: null,
      favorite: false,
      protected: false,
      trashedAt: null,
      notes: '',
      attachments: const [],
      passwordHistory: const [],
      createdAt: 1,
      updatedAt: 100,
    ),
  );
}

/// A bridge whose credential sync is refused, like iOS rejecting a QuickType update.
class _RefusingSyncBridge extends _FakeAutofillBridge {
  _RefusingSyncBridge({super.pending});

  @override
  Future<void> syncCredentials(
    List<AutofillCredential> credentials, {
    List<AutofillPasskey> passkeys = const [],
  }) async {
    throw PlatformException(code: 'autofill_sync_error');
  }
}

void main() {
  group('domain and package normalization', () {
    test('normalizes URLs and strips www', () {
      expect(
        normalizeAutofillDomain('https://www.GitHub.com/login'),
        'github.com',
      );
      expect(
        normalizeAutofillDomain('accounts.google.com'),
        'accounts.google.com',
      );
      expect(normalizeAutofillDomain('androidapp://com.example.app'), isNull);
      expect(normalizeAutofillDomain(''), isNull);
    });

    test('extracts android package names', () {
      expect(
        extractAndroidPackage('androidapp://com.example.bank/login'),
        'com.example.bank',
      );
      expect(extractAndroidPackage('https://example.com'), isNull);
    });

    test('extracts iOS App IDs and stores each app with its own scheme', () {
      expect(
        normalizeAutofillDomain('iosapp://ABCDE12345.com.example.app'),
        isNull,
      );
      expect(
        extractAppId('iosapp://ABCDE12345.com.example.app'),
        'ABCDE12345.com.example.app',
      );
      expect(extractAppId('androidapp://com.example.bank'), 'com.example.bank');
      expect(extractAppId('https://example.com'), isNull);
      expect(isAppleAppId('ABCDE12345.com.example.app'), isTrue);
      expect(isAppleAppId('com.example.app'), isFalse);
      expect(
        appIdUrl('ABCDE12345.com.example.app'),
        'iosapp://ABCDE12345.com.example.app',
      );
      expect(appIdUrl('com.example.app'), 'androidapp://com.example.app');
      final save = AutofillPendingSave.fromMap({
        'kind': 'password',
        'id': 'save:1',
        'username': 'u',
        'password': 'p',
        'domain': 'example.com',
        'saveAsNew': true,
      });
      expect(save.saveAsNew, isTrue);
      expect(
        AutofillPendingSave.fromMap({'username': 'u', 'password': 'p'})
            .saveAsNew,
        isFalse,
      );
    });
  });

  group('extractAutofillCredentials and matching', () {
    test('extracts username, email fallback, domains and package names', () {
      final packs = PackRegistry();
      final items = [
        _makeLogin(
          id: 'i1',
          title: 'GitHub',
          username: 'octocat',
          password: 's3cr3t-value',
          urls: ['https://github.com/login', 'androidapp://com.github.android'],
        ),
        _makeLogin(
          id: 'i2',
          title: 'Work Mail',
          email: 'alice@example.org',
          password: 'mail-value',
          urls: ['https://mail.example.org'],
        ),
      ];

      final creds = extractAutofillCredentials(items, packs);
      expect(creds, hasLength(2));
      expect(creds[0].username, 'octocat');
      expect(creds[0].domains, ['github.com']);
      expect(creds[0].packageNames, ['com.github.android']);
      expect(creds[1].username, 'alice@example.org');
      expect(creds[1].domains, ['mail.example.org']);

      final byDomain = matchCredentialsForTarget(
        creds,
        domain: 'gist.github.com',
      );
      expect(byDomain.map((c) => c.itemId), ['i1']);

      final byPkg = matchCredentialsForTarget(
        creds,
        packageName: 'com.github.android',
      );
      expect(byPkg.map((c) => c.itemId), ['i1']);
    });

    test('does not match distinct domains sharing a multi-label public suffix (e.g. co.uk, github.io)', () {
      final packs = PackRegistry();
      final items = [
        _makeLogin(
          id: 'bank',
          title: 'Barclays UK',
          username: 'alice',
          password: 'secret',
          urls: ['https://barclays.co.uk/login'],
        ),
        _makeLogin(
          id: 'pages',
          title: 'Alice Site',
          username: 'alice',
          password: 'secret',
          urls: ['https://alice.github.io'],
        ),
      ];
      final creds = extractAutofillCredentials(items, packs);

      expect(matchCredentialsForTarget(creds, domain: 'evil.co.uk'), isEmpty);
      expect(
        matchCredentialsForTarget(creds, domain: 'evil.github.io'),
        isEmpty,
      );
      expect(
        matchCredentialsForTarget(
          creds,
          domain: 'online.barclays.co.uk',
        ).map((c) => c.itemId),
        ['bank'],
      );
    });

    test('extracts passkeys from ItemFieldPasskey fields', () {
      final passkeyItem = VaultItem(
        'v1',
        ItemRecord(
          schema: LisoRecordSchemas.item,
          id: 'pk1',
          template: const ItemTemplateRef(
            packId: 'core-vault',
            templateId: 'liso.passkey',
            templateVersion: 1,
          ),
          title: 'GitHub Passkey',
          fields: [
            ItemFieldPasskey(
              id: 'passkey',
              sensitive: true,
              value: const PasskeyValue(
                credentialId: 'Y3JlZF8xMjM',
                rpId: 'GitHub.com',
                rpName: 'GitHub',
                userHandle: 'dXNlcl8x',
                userName: 'octocat',
                userDisplayName: 'The Octocat',
                privateKey: 'cHJpdl9rZXk',
                algorithm: -7,
                signCount: 4,
                discoverable: true,
                createdAt: 1000,
              ),
            ),
          ],
          urls: const [],
          appIds: const [],
          tags: const [],
          folderId: null,
          favorite: false,
          protected: false,
          trashedAt: null,
          notes: '',
          attachments: const [],
          passwordHistory: const [],
          createdAt: 1,
          updatedAt: 100,
        ),
      );
      final extracted = extractAutofillPasskeys([passkeyItem]);
      expect(extracted, hasLength(1));
      expect(extracted.first.rpId, 'github.com');
      expect(extracted.first.userName, 'octocat');
      expect(extracted.first.credentialId, 'Y3JlZF8xMjM');
      expect(extracted.first.signCount, 4);
    });
  });

  group('AutofillScreen widget', () {
    testWidgets(
      'shows active status, sandbox form, and triggers settings/clear',
      (tester) async {
        await testPrefs();
        await initLocalization(quiet: true);
        final bridge = _FakeAutofillBridge(supported: true, enabled: true);
        await tester.runAsync(() async {
          await tester.pumpWidget(
            LisoLocalization(
              child: ProviderScope(
                overrides: [
                  autofillBridgeProvider.overrideWithValue(bridge),
                  lisoOrNullProvider.overrideWithValue(null),
                  packsProvider.overrideWithValue(PackRegistry()),
                ],
                child: Builder(
                  builder: (context) => MaterialApp(
                    localizationsDelegates: context.l10nDelegates,
                    supportedLocales: supportedLocales,
                    locale: context.l10nLocale,
                    home: const AutofillScreen(),
                  ),
                ),
              ),
            ),
          );
          for (var i = 0; i < 10; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
        });
        await tester.pumpAndSettle();

        expect(find.text('Liso AutoFill is active'), findsOneWidget);
        expect(find.byKey(const Key('autofill.test_username')), findsOneWidget);
        expect(find.byKey(const Key('autofill.test_password')), findsOneWidget);

        await tester.tap(find.byKey(const Key('autofill.open_settings')));
        await tester.pumpAndSettle();
        expect(bridge.openedSettings, isTrue);

        await tester.tap(find.byKey(const Key('autofill.clear_cache')));
        await tester.pumpAndSettle();
        expect(bridge.cleared, isTrue);
      },
    );

    testWidgets(
      'renders cleanly on narrow phone screens without overflow when disabled',
      (tester) async {
        await testPrefs();
        await initLocalization(quiet: true);
        final bridge = _FakeAutofillBridge(supported: true, enabled: false);

        for (final size in const [Size(360, 640), Size(320, 568)]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.runAsync(() async {
            await tester.pumpWidget(
              LisoLocalization(
                child: ProviderScope(
                  overrides: [
                    autofillBridgeProvider.overrideWithValue(bridge),
                    lisoOrNullProvider.overrideWithValue(null),
                    packsProvider.overrideWithValue(PackRegistry()),
                  ],
                  child: Builder(
                    builder: (context) => MaterialApp(
                      localizationsDelegates: context.l10nDelegates,
                      supportedLocales: supportedLocales,
                      locale: context.l10nLocale,
                      home: const AutofillScreen(),
                    ),
                  ),
                ),
              ),
            );
            for (var i = 0; i < 6; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 20));
              await tester.pump();
            }
          });
          await tester.pumpAndSettle();

          expect(find.text('Enable Liso AutoFill'), findsOneWidget);
          expect(
            find.byKey(const Key('autofill.open_settings')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('autofill.sync_now')), findsOneWidget);
          expect(find.byKey(const Key('autofill.clear_cache')), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      'shows Apple provider limit hint and switches button to AutoFill settings when prompt does not enable',
      (tester) async {
        await testPrefs();
        await initLocalization(quiet: true);
        final bridge = _FakeAutofillBridge(
          supported: true,
          enabled: false,
          openSettingsResult: false,
        );
        await tester.runAsync(() async {
          await tester.pumpWidget(
            LisoLocalization(
              child: ProviderScope(
                overrides: [
                  autofillBridgeProvider.overrideWithValue(bridge),
                  lisoOrNullProvider.overrideWithValue(null),
                  packsProvider.overrideWithValue(PackRegistry()),
                ],
                child: Builder(
                  builder: (context) => MaterialApp(
                    localizationsDelegates: context.l10nDelegates,
                    supportedLocales: supportedLocales,
                    locale: context.l10nLocale,
                    home: const AutofillScreen(),
                  ),
                ),
              ),
            ),
          );
          for (var i = 0; i < 6; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
        });
        await tester.pumpAndSettle();

        expect(find.text('Enable AutoFill'), findsOneWidget);
        expect(
          find.byKey(const Key('autofill.apple_limit_hint')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('autofill.open_settings')));
        await tester.pumpAndSettle();

        expect(bridge.openedSettings, isTrue);
        expect(
          find.byKey(const Key('autofill.apple_limit_hint')),
          findsOneWidget,
        );
        expect(find.text('AutoFill settings'), findsOneWidget);
      },
    );
  });

  group(
    'AutofillController passkey persistence, pending saves, and Travel Mode',
    () {
      test('persists pending passkeys as liso.passkey, retains pending password saves across bumps, and respects Travel Mode', () async {
        final bridge = _FakeAutofillBridge(
          supported: true,
          enabled: true,
          pending: [
            const AutofillPendingSave(
              id: 'pending:pk-1',
              kind: 'passkey',
              title: 'GitHub',
              username: 'octocat',
              password: '',
              rpId: 'github.com',
              rpName: 'GitHub',
              credentialId: 'Y3JlZC1wZW5kaW5n',
              userHandle: 'dXNlci0x',
              privateKey: 'MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg',
              algorithm: -7,
              signCount: 0,
              createdAtMs: 1700000000000,
            ),
            const AutofillPendingSave(
              id: 'pw-1',
              title: 'Example Login',
              username: 'alice',
              password: 'pw-value',
              domain: 'example.com',
            ),
          ],
        );
        final c = ProviderContainer(
          overrides: [
            ...testOverrides(prefs: await testPrefs()),
            autofillBridgeProvider.overrideWithValue(bridge),
          ],
        );
        addTearDown(c.dispose);
        final liso = await c.read(lisoProvider.future);
        c.listen(lisoStateProvider, (_, _) {});
        c.listen(autofillControllerProvider, (_, _) {});
        await liso.createAccount(password: testPassword);
        await c.read(autofillControllerProvider.notifier).refresh();
        // Let microtasks/vaultRevisionProvider rebuild finish.
        await Future<void>.delayed(const Duration(milliseconds: 50));

        // 1. Passkey was persisted with its ItemFieldPasskey private key intact & synced to native!
        final items = liso.items.list();
        final pkItem = items
            .firstWhere((vi) => vi.item.template.templateId == 'liso.passkey')
            .item;
        final pkField = pkItem.fields.whereType<ItemFieldPasskey>().single;
        expect(pkField.value?.credentialId, 'Y3JlZC1wZW5kaW5n');
        expect(
          pkField.value?.privateKey,
          'MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg',
        );
        expect(
          bridge.syncedPasskeys.map((p) => p.credentialId),
          contains('Y3JlZC1wZW5kaW5n'),
        );
        // 2. The password save was imported without asking again (the user tapped "Save" in
        //    Android's prompt), stores 'website' (not 'url') on liso.login, and left the queue.
        final savedLogin = liso.items
            .list()
            .firstWhere((vi) => vi.item.title == 'Example Login')
            .item;
        expect(savedLogin.template.templateId, 'liso.login');
        expect(
          fieldValue(savedLogin.fields.firstWhere((f) => f.id == 'website')),
          'https://example.com',
        );
        expect(
          fieldValue(savedLogin.fields.firstWhere((f) => f.id == 'password')),
          'pw-value',
        );
        expect(bridge.queued, isEmpty);
        expect(c.read(autofillControllerProvider).pendingSaves, isEmpty);

        // 4. Enabling Travel Mode with no travel-safe vaults strips hidden credentials & passkeys from native AutoFill!
        await liso.travelMode.enable();
        await c.read(autofillControllerProvider.notifier).refresh();
        expect(bridge.synced, isEmpty);
        expect(bridge.syncedPasskeys, isEmpty);
      });

      test('a save for a login already in the vault updates its password instead of duplicating', () async {
        final bridge = _FakeAutofillBridge();
        final c = ProviderContainer(
          overrides: [
            ...testOverrides(prefs: await testPrefs()),
            autofillBridgeProvider.overrideWithValue(bridge),
          ],
        );
        addTearDown(c.dispose);
        final liso = await c.read(lisoProvider.future);
        c.listen(lisoStateProvider, (_, _) {});
        c.listen(autofillControllerProvider, (_, _) {});
        final notices = <String>[];
        c.read(autofillNoticesProvider).stream.listen(notices.add);
        await liso.createAccount(password: testPassword);
        final ctrl = c.read(autofillControllerProvider.notifier);
        await ctrl.refresh();
        final existing = await liso.items.create(
          vaultId: liso.personalVaultId,
          templateId: 'liso.login',
          title: 'Keep',
          values: {'username': 'Bob', 'password': 'old-pw'},
          urls: [ItemUrl(url: 'https://keep.example', match: UrlMatch.domain)],
        );
        int logins() => liso.items
            .list()
            .where((vi) => vi.item.template.templateId == 'liso.login')
            .length;
        String pw() => fieldValue(
          liso.items
              .get(liso.personalVaultId, existing.id)!
              .fields
              .firstWhere((f) => f.id == 'password'),
        ) as String;

        // Same site + username (case-insensitive), new password: updated in place.
        bridge.enqueue(
          const AutofillPendingSave(
            id: 'pw-new',
            title: 'keep.example',
            username: 'bob',
            password: 'new-pw',
            domain: 'keep.example',
          ),
        );
        await ctrl.importPending();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(logins(), 1);
        expect(pw(), 'new-pw');
        expect(bridge.queued, isEmpty);

        // Same password again: acknowledged, nothing written.
        bridge.enqueue(
          const AutofillPendingSave(
            id: 'pw-same',
            title: 'keep.example',
            username: 'bob',
            password: 'new-pw',
            domain: 'keep.example',
          ),
        );
        await ctrl.importPending();
        expect(logins(), 1);
        expect(bridge.queued, isEmpty);

        // A different username on the same site is a new login; an app save is matched by
        // package name.
        bridge
          ..enqueue(
            const AutofillPendingSave(
              id: 'pw-other',
              title: 'keep.example',
              username: 'carol',
              password: 'c-pw',
              domain: 'keep.example',
            ),
          )
          ..enqueue(
            const AutofillPendingSave(
              id: 'pw-app',
              title: 'Keep App',
              username: 'dave',
              password: 'd-pw',
              packageName: 'com.keep.app',
            ),
          );
        await ctrl.importPending();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(logins(), 3);
        final app = liso.items.list().firstWhere(
          (vi) => vi.item.title == 'Keep App',
        );
        expect(
          app.item.urls.map((u) => u.url),
          contains('androidapp://com.keep.app'),
        );
        expect(bridge.queued, isEmpty);
        expect(notices, hasLength(3));
      });

      test('iOS saves: "Save as New Login" keeps both logins, app saves use iosapp://', () async {
        final bridge = _FakeAutofillBridge();
        final c = ProviderContainer(
          overrides: [
            ...testOverrides(prefs: await testPrefs()),
            autofillBridgeProvider.overrideWithValue(bridge),
          ],
        );
        addTearDown(c.dispose);
        final liso = await c.read(lisoProvider.future);
        c.listen(lisoStateProvider, (_, _) {});
        c.listen(autofillControllerProvider, (_, _) {});
        await liso.createAccount(password: testPassword);
        final ctrl = c.read(autofillControllerProvider.notifier);
        await ctrl.refresh();
        final existing = await liso.items.create(
          vaultId: liso.personalVaultId,
          templateId: 'liso.login',
          title: 'Keep',
          values: {'username': 'bob', 'password': 'old-pw'},
          urls: [ItemUrl(url: 'https://keep.example', match: UrlMatch.domain)],
        );
        List<VaultItem> logins() => liso.items
            .list()
            .where((vi) => vi.item.template.templateId == 'liso.login')
            .toList();

        bridge
          ..enqueue(
            const AutofillPendingSave(
              id: 'save:new',
              title: 'keep.example',
              username: 'bob',
              password: 'second-pw',
              domain: 'keep.example',
              saveAsNew: true,
            ),
          )
          ..enqueue(
            const AutofillPendingSave(
              id: 'save:app',
              title: 'Keep App',
              username: 'dave',
              password: 'd-pw',
              packageName: 'ABCDE12345.com.keep.app',
            ),
          );
        await ctrl.importPending();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(logins(), hasLength(3));
        final kept = liso.items.get(liso.personalVaultId, existing.id)!;
        expect(
          fieldValue(kept.fields.firstWhere((f) => f.id == 'password')),
          'old-pw',
        );
        final app = logins().firstWhere((vi) => vi.item.title == 'Keep App');
        expect(
          app.item.urls.map((u) => u.url),
          contains('iosapp://ABCDE12345.com.keep.app'),
        );
        expect(bridge.queued, isEmpty);

        // The next save from the same iOS app updates that login instead of adding another.
        bridge.enqueue(
          const AutofillPendingSave(
            id: 'save:app2',
            title: 'Keep App',
            username: 'Dave',
            password: 'd-pw-2',
            packageName: 'ABCDE12345.com.keep.app',
          ),
        );
        await ctrl.importPending();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(logins(), hasLength(3));
        final updated = liso.items.get(liso.personalVaultId, app.item.id)!;
        expect(
          fieldValue(updated.fields.firstWhere((f) => f.id == 'password')),
          'd-pw-2',
        );
      });

      test(
        'saves from websites in one browser never overwrite each other',
        () async {
          final bridge = _FakeAutofillBridge();
          final c = ProviderContainer(
            overrides: [
              ...testOverrides(prefs: await testPrefs()),
              autofillBridgeProvider.overrideWithValue(bridge),
            ],
          );
          addTearDown(c.dispose);
          final liso = await c.read(lisoProvider.future);
          c.listen(lisoStateProvider, (_, _) {});
          c.listen(autofillControllerProvider, (_, _) {});
          await liso.createAccount(password: testPassword);
          final ctrl = c.read(autofillControllerProvider.notifier);
          await ctrl.refresh();

          // Android reports the browser's package for every website. Same email on two sites,
          // plus a sibling subdomain, must stay three logins.
          AutofillPendingSave web(String id, String domain, String password) =>
              AutofillPendingSave(
                id: id,
                title: domain,
                username: 'sam@example.com',
                password: password,
                domain: domain,
                packageName: 'com.android.chrome',
              );
          for (final save in [
            web('a', 'shop.example', 'shop-pw'),
            web('b', 'bank.example', 'bank-pw'),
            web('c', 'admin.shop.example', 'admin-pw'),
          ]) {
            bridge.enqueue(save);
            await ctrl.importPending();
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }

          final logins = liso.items
              .list()
              .where((vi) => vi.item.template.templateId == 'liso.login')
              .toList();
          expect(
            {
              for (final vi in logins)
                vi.item.title: fieldValue(
                  vi.item.fields.firstWhere((f) => f.id == 'password'),
                ),
            },
            {
              'shop.example': 'shop-pw',
              'bank.example': 'bank-pw',
              'admin.shop.example': 'admin-pw',
            },
          );
          // A website login is not linked to the browser app, or it would be offered everywhere.
          for (final vi in logins) {
            expect(
              vi.item.urls.map((u) => u.url),
              isNot(contains('androidapp://com.android.chrome')),
            );
          }
        },
      );

      test(
        'an unverified website claim never changes an existing login',
        () async {
          final bridge = _FakeAutofillBridge();
          final c = ProviderContainer(
            overrides: [
              ...testOverrides(prefs: await testPrefs()),
              autofillBridgeProvider.overrideWithValue(bridge),
            ],
          );
          addTearDown(c.dispose);
          final liso = await c.read(lisoProvider.future);
          c.listen(lisoStateProvider, (_, _) {});
          c.listen(autofillControllerProvider, (_, _) {});
          await liso.createAccount(password: testPassword);
          final ctrl = c.read(autofillControllerProvider.notifier);
          await ctrl.refresh();
          final bank = await liso.items.create(
            vaultId: liso.personalVaultId,
            templateId: 'liso.login',
            title: 'Bank',
            values: {'username': 'kim', 'password': 'real-pw'},
            urls: [
              ItemUrl(url: 'https://bank.example', match: UrlMatch.domain),
            ],
          );
          // An app Liso can't verify said it shows bank.example.
          bridge.enqueue(
            const AutofillPendingSave(
              id: 'spoof',
              title: 'bank.example',
              username: 'kim',
              password: 'attacker-pw',
              domain: 'bank.example',
              domainVerified: false,
            ),
          );
          await ctrl.importPending();
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(
            fieldValue(
              liso.items
                  .get(liso.personalVaultId, bank.id)!
                  .fields
                  .firstWhere((f) => f.id == 'password'),
            ),
            'real-pw',
          );
          expect(
            liso.items
                .list()
                .where((vi) => vi.item.template.templateId == 'liso.login')
                .length,
            2,
          );
          expect(bridge.queued, isEmpty);
        },
      );

      test(
        'a refused credential sync still imports saves and updates status',
        () async {
          final bridge = _RefusingSyncBridge(
            pending: [
              const AutofillPendingSave(
                id: 'pw-refused',
                title: 'refused.example',
                username: 'zoe',
                password: 'pw-1',
                domain: 'refused.example',
              ),
            ],
          );
          final c = ProviderContainer(
            overrides: [
              ...testOverrides(prefs: await testPrefs()),
              autofillBridgeProvider.overrideWithValue(bridge),
            ],
          );
          addTearDown(c.dispose);
          final liso = await c.read(lisoProvider.future);
          c.listen(lisoStateProvider, (_, _) {});
          c.listen(autofillControllerProvider, (_, _) {});
          await liso.createAccount(password: testPassword);
          await c.read(autofillControllerProvider.notifier).refresh();

          final status = c.read(autofillControllerProvider);
          expect(status.supported, isTrue);
          expect(status.lastSyncedAt, isNull);
          expect(bridge.queued, isEmpty);
          expect(
            liso.items.list().where((vi) => vi.item.title == 'refused.example'),
            hasLength(1),
          );
        },
      );

      test('nothing is imported while the vault is locked', () async {
        final bridge = _FakeAutofillBridge(
          pending: [
            const AutofillPendingSave(
              id: 'pw-locked',
              title: 'Locked',
              username: 'eve',
              password: 'pw',
              domain: 'locked.example',
            ),
          ],
        );
        final c = ProviderContainer(
          overrides: [
            ...testOverrides(prefs: await testPrefs()),
            autofillBridgeProvider.overrideWithValue(bridge),
          ],
        );
        addTearDown(c.dispose);
        await c.read(lisoProvider.future);
        c.listen(autofillControllerProvider, (_, _) {});
        await c.read(autofillControllerProvider.notifier).importPending();
        expect(bridge.queued, hasLength(1));
      });
    },
  );
}
