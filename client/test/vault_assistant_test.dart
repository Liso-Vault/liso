// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/assistant/ai_provider.dart';
import 'package:liso/features/assistant/metadata_sanitizer.dart';
import 'package:liso/features/assistant/organizer_plan.dart';
import 'package:liso/features/health/guided_rotation.dart';
import 'package:liso/features/shell/command_palette.dart';
import 'package:liso/features/support/secret_guard.dart';
import 'package:liso/features/support/support_chat_client.dart';
import 'package:liso/features/vault/smart_cleanup.dart';
import 'package:liso/features/vault/vault_plan.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/state/vault_repository.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  test('support blocks secrets embedded in surrounding text', () {
    expect(
      containsSecret('Please help with la1synthetic_test_fixture'),
      isTrue,
    );
    expect(
      containsSecret('My fixture is test-pass-741!', known: ['test-pass-741!']),
      isTrue,
    );
    expect(containsSecret('I entered 1234 in error', known: ['1234']), isTrue);
    expect(
      containsSecret(
        'My recovery words: abandon abandon abandon abandon '
        'abandon abandon abandon abandon abandon abandon abandon about. Help!',
      ),
      isTrue,
    );
    expect(containsSecret('How can I restore a device?'), isFalse);
  });

  test('support sends app headers and limits citation destinations', () async {
    final client = MockClient((request) async {
      expect(request.headers['X-Liso-Client'], 'app');
      expect(request.followRedirects, isFalse);
      expect(jsonDecode(request.body), {
        'messages': [
          {'role': 'user', 'content': 'Where can I get help?'},
        ],
        'clientContext': {'source': 'app'},
      });
      return http.Response(
        jsonEncode({
          'reply': 'See the guide.',
          'sources': [
            {'title': 'Guide', 'url': 'https://lisovault.com/support'},
            {'title': 'Invalid', 'url': 'https://example.org/support'},
          ],
          'suggestEmail': true,
        }),
        200,
      );
    });
    final reply = await fetchSupportReply(
      client,
      [
        {'role': 'user', 'content': 'Where can I get help?'},
      ],
      {'source': 'app'},
    );
    expect(reply.sources.single.$1, 'Guide');
    expect(reply.suggestEmail, isTrue);

    final blockedClient = MockClient(
      (_) async => http.Response(
        jsonEncode({'error': 'blocked', 'code': 'secret_blocked'}),
        400,
      ),
    );
    await expectLater(
      fetchSupportReply(
        blockedClient,
        [
          {'role': 'user', 'content': 'hello'},
        ],
        {'source': 'app'},
      ),
      throwsA(
        isA<SupportChatException>().having(
          (e) => e.code,
          'code',
          'secret_blocked',
        ),
      ),
    );
  });

  test('palette prefers exact matches and matches tokens across fields', () {
    expect(
      paletteScore(['git'], ['Git']),
      greaterThan(paletteScore(['git'], ['GitHub'])!),
    );
    expect(paletteScore(['gthb', 'work'], ['GitHub', 'Work']), isNotNull);
    expect(paletteScore(['gthb', 'work'], ['GitHub']), isNull);
  });

  test('provider only permits plain HTTP for loopback and handles structured replies', () async {
    expect(
      () => organizerEndpoint(
        'http://example.org/v1',
        OrganizerProvider.compatible,
      ),
      throwsFormatException,
    );
    final uri = organizerEndpoint(
      'http://127.0.0.1:11434/v1/',
      OrganizerProvider.compatible,
    );
    expect(uri.path, '/v1/chat/completions');
    final request = OrganizerRequest(
      endpoint: uri,
      provider: OrganizerProvider.compatible,
      model: 'fixture',
      prompt: 'Organize my items',
      items: const [],
    );
    final client = MockClient((sent) async {
      expect(sent.body, request.body);
      expect(sent.followRedirects, isFalse);
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': '{"operations":[]}'},
            },
          ],
        }),
        200,
      );
    });
    expect(await request.complete(client, ''), {'operations': <Object?>[]});

    final anthropicRequest = OrganizerRequest(
      endpoint: organizerEndpoint(
        'https://api.anthropic.com/v1',
        OrganizerProvider.anthropic,
      ),
      provider: OrganizerProvider.anthropic,
      model: 'claude-fixture',
      prompt: 'Organize my items',
      items: const [],
    );
    final fencedClient = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'content': [
            {
              'type': 'text',
              'text': '```json\n{"answer":"Done","operations":[]}\n```',
            },
          ],
        }),
        200,
      ),
    );
    expect(await anthropicRequest.complete(fencedClient, 'sk-test-key'), {
      'answer': 'Done',
      'operations': <Object?>[],
    });
  });

  testWidgets(
    'palette keyboard navigation opens Smart Cleanup and rotation saves after consent',
    (tester) async {
      final store = MemoryLocalStore();
      final keys = InMemorySecureKeyStore();
      final (vault, id) = (await tester.runAsync(() async {
        final liso = await openTestLiso(store: store, keyStore: keys);
        await liso.createAccount(password: testPassword);
        final item = await liso.items.create(
          templateId: 'liso.login',
          title: 'Rotation fixture',
          values: {'password': 'synthetic-old-value'},
        );
        final pair = (liso.personalVaultId, item.id);
        await liso.close();
        return pair;
      }))!;
      final container = await pumpLisoApp(
        tester,
        testOverrides(
          prefs: await testPrefs({
            'auto_lock_seconds': 0,
            'clipboard_clear_seconds': 0,
          }),
          store: store,
          keyStore: keys,
        ),
      );
      tester.view
        ..physicalSize = const Size(420, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await enterKey(tester, 'unlock.password', testPassword);
      await tapKey(tester, 'unlock.submit');
      final router = container.read(routerProvider);
      router.go('/vault');
      await settle(tester);
      // On phones the Command Palette lives in the Vault tools menu.
      await tapKey(tester, 'vault.more');
      await tapKey(tester, 'vault.palette');
      await settle(tester);
      await enterKey(tester, 'palette.search', '>cleanup');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(router.routeInformationProvider.value.uri.path, '/vault/cleanup');

      final liso = container.read(lisoOrNullProvider)!;
      final screen = tester.element(find.byType(Scaffold).last);
      unawaited(showGuidedRotation(screen, [(vault, id, 'password')]));
      await settle(tester);
      await tester.tap(find.text('Continue'));
      await settle(tester);
      await tester.tap(find.text('Password Generator'));
      await settle(tester);
      expect(liso.items.get(vault, id)!.passwordHistory, isEmpty);

      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.tap(find.text('Copy new password'));
      await settle(tester);
      expect(copied?.isNotEmpty, isTrue);
      expect(liso.items.get(vault, id)!.passwordHistory, isEmpty);
      await tester.tap(find.text('The website accepted it. Save to Liso'));
      await settle(tester);
      final saved = liso.items.get(vault, id)!;
      expect(
        saved.passwordHistory.single.value == 'synthetic-old-value',
        isTrue,
      );
      expect(rotationField(saved, 'password')!.value == copied, isTrue);
    },
  );

  group('unlocked vault', () {
    late Liso liso;
    late VaultRepository repo;
    late String vault;
    const sample = 'test-pass-741!';
    const replacement = 'new-test-469!';

    setUp(() async {
      liso = await openTestLiso();
      await liso.createAccount(password: testPassword);
      vault = liso.personalVaultId;
      repo = VaultRepository(liso);
    });
    tearDown(() async => liso.close());

    Future<ItemRecord> item({
      String title = 'GitHub',
      String password = sample,
      bool protected = false,
    }) async {
      final draft = patchItem(repo.newItem('liso.login', title: title), {
        'protected': protected,
        'notes': 'private note fixture',
        'urls': [
          const ItemUrl(
            url: 'https://github.com/path?token=private-query',
            match: UrlMatch.domain,
          ).toJson(),
        ],
      });
      return liso.items.save(
        vault,
        patchItem(draft, {
          'fields': [
            for (final field in draft.fields)
              switch (field.id) {
                'password' => withFieldValue(field, password).toJson(),
                'username' => withFieldValue(
                  field,
                  'fixture@example.org',
                ).toJson(),
                _ => field.toJson(),
              },
          ],
        }),
      );
    }

    test('model snapshot excludes record IDs, protected records, and vault secrets', () async {
      final login = await item(title: 'GitHub $sample');
      await item(title: 'Protected fixture', protected: true);
      OrganizerSelection snapshot({bool usernames = false}) =>
          OrganizerSelection.capture(
            repo,
            vaultId: vault,
            includeUsernames: usernames,
            health: null,
            page: 0,
          );
      final raw = jsonEncode(snapshot().metadata);
      for (final excluded in [
        vault,
        login.id,
        sample,
        'private note fixture',
        'private-query',
        'Protected fixture',
        'fixture@example.org',
      ]) {
        expect(raw, isNot(contains(excluded)));
      }
      expect(raw, contains('[REDACTED]'));
      expect(raw, contains('github.com'));
      expect(
        jsonEncode(snapshot(usernames: true).metadata),
        contains('fixture@example.org'),
      );
      for (final bad in [
        {'op': 'update_password', 'item': 1},
        {'op': 'rename_title', 'item': 450, 'name': 'Other vault'},
        {'op': 'rename_title', 'item': 1, 'name': '', 'password': sample},
      ]) {
        expect(
          () => organizerPlan(repo, snapshot(), [bad]),
          throwsFormatException,
        );
      }

      final foldersPlan = organizerPlan(repo, snapshot(), [
        {'op': 'create_folder', 'item': 1, 'name': 'Work'},
        {'op': 'create_folder', 'item': 1, 'name': 'Finance'},
      ]);
      expect(foldersPlan.proposals, hasLength(2));
      expect(foldersPlan.proposals.map((p) => p.folder), ['Work', 'Finance']);
      expect(
        () => organizerPlan(repo, snapshot(), [
          {'op': 'create_folder', 'item': 1, 'name': 'Work'},
          {'op': 'create_folder', 'item': 1, 'name': 'work'},
        ]),
        throwsFormatException,
      );
    });

    test(
      'cleanup suggests a folder, applies selected edits, and undoes them',
      () async {
        final login = await item();
        final plan = autoOrganize(repo, bundledPacks().domains);
        expect(plan.proposals, hasLength(1));
        expect(repo.find(vault, login.id)!.item.folderId, isNull);
        final result = await plan.apply(repo, {0}, canQueueRotation: false);
        final after = repo.find(vault, login.id)!.item;
        expect(after.tags, contains('dev'));
        expect(repo.folders(vault).single.nameValue, 'Developer');
        expect(result.skipped, 0);
        expect(await result.undo(repo), 0);
        expect(repo.find(vault, login.id)!.item.folderId, isNull);
        expect(repo.folders(vault), isEmpty);
      },
    );

    test('an outdated plan cannot override a newer local item edit', () async {
      final login = await item();
      final plan = autoOrganize(repo, bundledPacks().domains);
      await liso.items.save(vault, patchItem(login, {'title': 'Edited'}));
      final result = await plan.apply(repo, {0}, canQueueRotation: false);
      expect(result.skipped, 1);
      expect(result.changes, isEmpty);
      expect(repo.find(vault, login.id)!.item.title, 'Edited');
      expect(repo.folders(vault), isEmpty);
    });

    test('duplicate merge keeps missing fields and the alternate password, then undoes Trash', () async {
      final original = await item();
      final duplicate = await item(password: replacement);
      final plan = autoOrganize(repo, bundledPacks().domains);
      expect(plan.proposals, hasLength(2));
      final merge = mergeProposal(vault, [original, duplicate])!;
      expect(merge.merged!.passwordHistory.single.value == replacement, isTrue);
      final merged = await organizerPlan(
        repo,
        OrganizerSelection.capture(
          repo,
          vaultId: vault,
          includeUsernames: false,
          health: null,
          page: 0,
        ),
        [
          {
            'op': 'suggest_duplicate_merge',
            'item': 1,
            'duplicates': [2],
          },
        ],
      ).apply(repo, {0}, canQueueRotation: false);
      expect(liso.items.list(), hasLength(1));
      expect(liso.items.list(trashed: true), hasLength(1));
      expect(await merged.undo(repo), 0);
      expect(liso.items.list(), hasLength(2));
      expect(liso.items.list(trashed: true), isEmpty);
    });

    test('conditional password save archives the original and rejects a stale save', () async {
      final original = await item();
      final next = patchItem(original, {
        'fields': [
          for (final field in original.fields)
            (field.id == 'password'
                    ? withFieldValue(field, replacement)
                    : field)
                .toJson(),
        ],
      });
      final saved = await liso.items.save(vault, next, expected: original);
      expect(saved.passwordHistory.single.value == sample, isTrue);
      await expectLater(
        liso.items.save(vault, next, expected: original),
        throwsA(isA<LisoStateException>()),
      );
    });
  });

  testWidgets(
    'review changes screen pre-selects proposals, shows applied summary, and supports undo and done',
    (tester) async {
      final store = MemoryLocalStore();
      final keys = InMemorySecureKeyStore();
      final (vault, id) = (await tester.runAsync(() async {
        final liso = await openTestLiso(store: store, keyStore: keys);
        await liso.createAccount(password: testPassword);
        final item = await liso.items.create(
          templateId: 'liso.login',
          title: 'GitHub',
          values: {'password': 'synthetic-old-value'},
          urls: const [
            ItemUrl(url: 'https://github.com/login', match: UrlMatch.domain),
          ],
        );
        final pair = (liso.personalVaultId, item.id);
        await liso.close();
        return pair;
      }))!;
      final container = await pumpLisoApp(
        tester,
        testOverrides(
          prefs: await testPrefs({
            'auto_lock_seconds': 0,
            'clipboard_clear_seconds': 0,
          }),
          store: store,
          keyStore: keys,
        ),
      );
      tester.view
        ..physicalSize = const Size(420, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await enterKey(tester, 'unlock.password', testPassword);
      await tapKey(tester, 'unlock.submit');

      final repo = container.read(vaultRepositoryProvider)!;
      final plan = autoOrganize(repo, bundledPacks().domains);
      expect(plan.proposals, hasLength(1));

      final screen = tester.element(find.byType(Scaffold).last);
      unawaited(reviewVaultPlan(screen, plan));
      await settle(tester);

      // Proposals are pre-selected with Clear toggle and count in Apply button.
      expect(find.text('Review changes'), findsOneWidget);
      expect(find.text('Clear'), findsOneWidget);
      expect(find.text('1 / 1'), findsOneWidget);
      expect(find.text('Apply selected changes (1)'), findsOneWidget);

      // Toggling Clear disables Apply and switches action to Select All.
      await tester.tap(find.text('Clear'));
      await settle(tester);
      expect(find.text('Select All'), findsOneWidget);
      expect(find.text('0 / 1'), findsOneWidget);
      expect(find.text('Apply selected changes'), findsOneWidget);

      // Re-select all and apply.
      await tester.tap(find.text('Select All'));
      await settle(tester);
      await tester.tap(find.text('Apply selected changes (1)'));
      await settle(tester);

      // Done state shows success hero, applied count, summary, Undo, and Done.
      expect(find.text('Save Successful'), findsOneWidget);
      expect(find.text('Records changed: 2'), findsOneWidget);
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(repo.find(vault, id)!.item.folderId, isNotNull);

      // Undo restores original state and pops the screen.
      await tester.tap(find.text('Undo'));
      await settle(tester, rounds: 20);
      expect(repo.find(vault, id)!.item.folderId, isNull);
      expect(repo.folders(vault), isEmpty);
      expect(find.text('Review changes'), findsNothing);

      // Let the undo toast dismiss, then re-open, apply, and dismiss with Done.
      await tester.pump(const Duration(seconds: 4));
      final freshPlan = autoOrganize(repo, bundledPacks().domains);
      unawaited(reviewVaultPlan(screen, freshPlan));
      await settle(tester);
      await tester.tap(find.text('Apply selected changes (1)'));
      await settle(tester);
      expect(find.text('Save Successful'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await settle(tester, rounds: 20);
      expect(find.text('Review changes'), findsNothing);
      expect(repo.find(vault, id)!.item.folderId, isNotNull);
    },
  );
}
