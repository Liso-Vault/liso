// SPDX-License-Identifier: AGPL-3.0-only
// Tests for v1 migration Path 2 (v1 Cloud Restore) and Path 4 (v1 Pro / Gumroad Carry-Over).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso/features/migration/legacy_cloud_service.dart';
import 'package:liso/features/migration/legacy_detect.dart';
import 'package:liso/features/migration/migration_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/ui/adaptive_sheet.dart';
import 'package:liso/ui/theme.dart';
import 'package:liso_legacy_v1/liso_legacy_v1.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

const String _fixtures = '../dart/liso_legacy_v1/test/fixtures';

Map<String, Object?> get _vectors =>
    jsonDecode(File('$_fixtures/vectors.json').readAsStringSync())
        as Map<String, Object?>;

String get _testMnemonic {
  final wallets = (_vectors['wallets']! as List<Object?>)
      .cast<Map<String, Object?>>();
  return wallets.first['mnemonic']! as String;
}

String get _testAddress {
  final keys = LegacyV1Keys.fromMnemonic(_testMnemonic);
  try {
    return keys.address;
  } finally {
    keys.dispose();
  }
}

void main() {
  group('LegacyCloudService — Path 2 (v1 Cloud Restore)', () {
    test(
      'requests challenge, signs with EIP-191, fetches manifest, downloads and decrypts vault.liso',
      () async {
        final vaultBytes = File('$_fixtures/vault.liso').readAsBytesSync();
        final expectedAddress = _testAddress;
        const challengeToken = 'aabbccdd11223344aabbccdd11223344.9999999999999.sig';
        final challengeMessage =
            'Liso v1 migration\nAction: restore\nAddress: $expectedAddress\nChallenge: $challengeToken';
        final presignedVaultUrl =
            'https://gateway.storjshare.io/liso/$expectedAddress/vault.liso?X-Amz-Signature=ok';

        final calls = <String>[];
        final mockHttp = MockClient((req) async {
          calls.add('${req.method} ${req.url.path}');
          if (req.method == 'POST' &&
              req.url.path == LegacyCloudService.challengePath) {
            final body = jsonDecode(req.body) as Map<String, Object?>;
            expect(body['address'], expectedAddress);
            expect(body['purpose'], 'restore');
            return http.Response(
              jsonEncode({
                'address': expectedAddress,
                'challenge': challengeToken,
                'expires_at': 9999999999999,
                'message': challengeMessage,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (req.method == 'POST' &&
              req.url.path == LegacyCloudService.restorePath) {
            final body = jsonDecode(req.body) as Map<String, Object?>;
            expect(body['address'], expectedAddress);
            expect(body['challenge'], challengeToken);
            final sig = body['signature']! as String;
            final recovered = LegacyV1Keys.recoverAddress(sig, challengeMessage);
            expect(recovered, expectedAddress.toLowerCase());
            return http.Response(
              jsonEncode({
                'address': expectedAddress,
                'expires_at': 9999999999999,
                'vault': {
                  'key': '$expectedAddress/vault.liso',
                  'size': vaultBytes.length,
                  'etag': '"etag-vault-1"',
                  'last_modified': '2026-01-01T00:00:00.000Z',
                  'url': presignedVaultUrl,
                },
                'backups': [
                  {
                    'key': '$expectedAddress/Backups/1700000000000-vault.liso',
                    'size': vaultBytes.length,
                    'etag': '"etag-backup-1"',
                    'last_modified': '2025-12-31T00:00:00.000Z',
                    'url': '$presignedVaultUrl&backup=1',
                  },
                ],
                'files': <Object?>[],
                'files_truncated': false,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (req.method == 'GET' && req.url.toString() == presignedVaultUrl) {
            return http.Response.bytes(vaultBytes, 200);
          }
          return http.Response('not found', 404);
        });

        final service = LegacyCloudService(
          baseUrl: Uri.parse('https://api.lisovault.com'),
          httpClient: mockHttp,
        );
        final manifest = await service.fetchRestoreManifest(_testMnemonic);
        expect(manifest.hasAnyVault, isTrue);
        expect(manifest.vault, isNotNull);
        expect(manifest.backups, hasLength(1));
        expect(manifest.vaultCandidates, hasLength(2));

        final vault = await service.downloadAndDecryptVaultWithPhrase(
          object: manifest.vault!,
          v1Mnemonic: _testMnemonic,
        );
        expect(vault.items, isNotEmpty);

        // Commit into a fresh v2 vault (which has its own v2 recovery phrase).
        final liso = await openTestLiso();
        await liso.createAccount(password: testPassword);
        final plan = liso.legacy.plan(vault, v1Mnemonic: _testMnemonic);
        final preview = await commitLegacy(liso, plan);
        expect(preview.items, vault.items.length);
        expect(preview.hasSeedItem, isTrue);
        expect(calls, [
          'POST /cloud/v1/legacy/challenge',
          'POST /cloud/v1/legacy/restore',
          'GET /liso/$expectedAddress/vault.liso',
        ]);

        await liso.close();
        service.close();
      },
    );

    test('maps server error responses into LegacyCloudException', () async {
      final mockHttp = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'error': {
              'code': 'forbidden',
              'message': 'the v1 migration window has closed',
            },
          }),
          403,
          headers: {'content-type': 'application/json'},
        ),
      );
      final service = LegacyCloudService(
        baseUrl: Uri.parse('https://api.lisovault.com'),
        httpClient: mockHttp,
      );
      await expectLater(
        service.fetchRestoreManifest(_testMnemonic),
        throwsA(
          isA<LegacyCloudException>()
              .having((e) => e.code, 'code', 'forbidden')
              .having((e) => e.status, 'status', 403),
        ),
      );
      service.close();
    });

    test('handles empty restore manifest when no v1 vault exists in cloud', () async {
      final expectedAddress = _testAddress;
      const challengeToken = '11223344556677881122334455667788.9999999999999.sig';
      final challengeMessage =
          'Liso v1 migration\nAction: restore\nAddress: $expectedAddress\nChallenge: $challengeToken';
      final mockHttp = MockClient((req) async {
        if (req.url.path == LegacyCloudService.challengePath) {
          return http.Response(
            jsonEncode({
              'address': expectedAddress,
              'challenge': challengeToken,
              'expires_at': 9999999999999,
              'message': challengeMessage,
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'address': expectedAddress,
            'expires_at': 9999999999999,
            'vault': null,
            'backups': <Object?>[],
            'files': <Object?>[],
            'files_truncated': false,
          }),
          200,
        );
      });
      final service = LegacyCloudService(
        baseUrl: Uri.parse('https://api.lisovault.com'),
        httpClient: mockHttp,
      );
      final manifest = await service.fetchRestoreManifest(_testMnemonic);
      expect(manifest.hasAnyVault, isFalse);
      expect(manifest.vaultCandidates, isEmpty);
      service.close();
    });
  });

  group('LegacyCloudService — Path 4 (v1 Pro / Gumroad Carry-Over)', () {
    test('requires authenticated ApiClient to claim carry-over', () async {
      final service = LegacyCloudService(
        baseUrl: Uri.parse('https://api.lisovault.com'),
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      expect(service.canClaimPro, isFalse);
      await expectLater(
        service.claimProCarryOver(v1Mnemonic: _testMnemonic),
        throwsA(
          isA<LegacyCloudException>().having(
            (e) => e.code,
            'code',
            'sign_in_required',
          ),
        ),
      );
      service.close();
    });

    test(
      'requests authenticated challenge, verifies EIP-191 proof, sends optional Gumroad key and parses claim',
      () async {
        final expectedAddress = _testAddress;
        const challengeToken = 'fedcba9876543210fedcba9876543210.9999999999999.mac';
        final challengeMessage =
            'Liso v1 migration\nAction: claim\nAddress: $expectedAddress\nLiso account: acc_v2_123\nChallenge: $challengeToken';
        String? capturedGumroadKey;

        final mockApiHttp = MockClient((req) async {
          expect(req.headers['Authorization'], 'Bearer test-bearer-token');
          if (req.url.path == LegacyCloudService.challengePath) {
            final body = jsonDecode(req.body) as Map<String, Object?>;
            expect(body['address'], expectedAddress);
            expect(body['purpose'], 'claim');
            return http.Response(
              jsonEncode({
                'address': expectedAddress,
                'challenge': challengeToken,
                'expires_at': 9999999999999,
                'message': challengeMessage,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (req.url.path == LegacyCloudService.claimPath) {
            final body = jsonDecode(req.body) as Map<String, Object?>;
            expect(body['address'], expectedAddress);
            expect(body['challenge'], challengeToken);
            final sig = body['signature']! as String;
            expect(
              LegacyV1Keys.recoverAddress(sig, challengeMessage),
              expectedAddress.toLowerCase(),
            );
            capturedGumroadKey = body['gumroad_license_key'] as String?;
            return http.Response(
              jsonEncode({
                'claimed': true,
                'already_claimed': false,
                'plan': 'lifetime',
                'expires_at': null,
                'source': 'gumroad',
              }),
              201,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('not found', 404);
        });

        final api = ApiClient(
          serverUrl: Uri.parse('https://api.lisovault.com'),
          httpClient: mockApiHttp,
          tokenProvider: ({bool forceRefresh = false}) async =>
              'test-bearer-token',
        );
        final service = LegacyCloudService(
          baseUrl: api.serverUrl,
          api: api,
          httpClient: mockApiHttp,
        );
        expect(service.canClaimPro, isTrue);

        final result = await service.claimProCarryOver(
          v1Mnemonic: _testMnemonic,
          gumroadLicenseKey: '  GUMROAD-LIFE-1234  ',
        );
        expect(result.claimed, isTrue);
        expect(result.alreadyClaimed, isFalse);
        expect(result.plan, 'lifetime');
        expect(result.source, 'gumroad');
        expect(result.expiresAt, isNull);
        expect(capturedGumroadKey, 'GUMROAD-LIFE-1234');

        api.close();
        service.close();
      },
    );
  });

  group('MigrationScreen widget — Paths 2 & 4', () {
    testWidgets(
      'restores v1 cloud vault and claims Gumroad Pro carry-over through UI',
      (tester) async {
        final vaultBytes = File('$_fixtures/vault.liso').readAsBytesSync();
        final expectedAddress = _testAddress;
        const restoreChallenge =
            '0123456789abcdef0123456789abcdef.9999999999999.mac1';
        const claimChallenge =
            'abcdef0123456789abcdef0123456789.9999999999999.mac2';
        final restoreMessage =
            'Liso v1 migration\nAction: restore\nAddress: $expectedAddress\nChallenge: $restoreChallenge';
        final claimMessage =
            'Liso v1 migration\nAction: claim\nAddress: $expectedAddress\nLiso account: acc_ui\nChallenge: $claimChallenge';
        final presignedVaultUrl =
            'https://gateway.storjshare.io/liso/$expectedAddress/vault.liso?sig=ui';

        var claimedViaUi = false;
        final mockHttp = MockClient((req) async {
          if (req.url.path == LegacyCloudService.challengePath) {
            final body = jsonDecode(req.body) as Map<String, Object?>;
            final purpose = body['purpose']! as String;
            return http.Response(
              jsonEncode({
                'address': expectedAddress,
                'challenge': purpose == 'restore'
                    ? restoreChallenge
                    : claimChallenge,
                'expires_at': 9999999999999,
                'message': purpose == 'restore' ? restoreMessage : claimMessage,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (req.url.path == LegacyCloudService.restorePath) {
            return http.Response(
              jsonEncode({
                'address': expectedAddress,
                'expires_at': 9999999999999,
                'vault': {
                  'key': '$expectedAddress/vault.liso',
                  'size': vaultBytes.length,
                  'etag': '"etag-ui-vault"',
                  'url': presignedVaultUrl,
                },
                'backups': <Object?>[],
                'files': <Object?>[],
                'files_truncated': false,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (req.url.toString() == presignedVaultUrl) {
            return http.Response.bytes(vaultBytes, 200);
          }
          if (req.url.path == LegacyCloudService.claimPath) {
            claimedViaUi = true;
            return http.Response(
              jsonEncode({
                'claimed': true,
                'already_claimed': false,
                'plan': 'lifetime',
                'expires_at': null,
                'source': 'gumroad',
              }),
              201,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('not found', 404);
        });

        final api = ApiClient(
          serverUrl: Uri.parse('https://api.lisovault.com'),
          httpClient: mockHttp,
          tokenProvider: ({bool forceRefresh = false}) async => 'ui-token',
        );
        final cloudService = LegacyCloudService(
          baseUrl: api.serverUrl,
          api: api,
          httpClient: mockHttp,
          useIsolate: false,
        );

        final prefs = await testPrefs();
        final liso = (await tester.runAsync(() async {
          final engine = await openTestLiso();
          await engine.createAccount(password: testPassword);
          return engine;
        }))!;
        addTearDown(() async {
          await tester.runAsync(liso.close);
          api.close();
          cloudService.close();
        });

        await initLocalization(quiet: true);
        final screenKey = GlobalKey();
        await tester.runAsync(() async {
          await tester.pumpWidget(
            LisoLocalization(
              child: ProviderScope(
                overrides: [
                  ...testOverrides(prefs: prefs, opener: (_) async => liso),
                  legacyCloudServiceProvider.overrideWithValue(cloudService),
                ],
                child: Builder(
                  builder: (context) => MaterialApp(
                    theme: buildTheme(null, brightness: Brightness.light),
                    localizationsDelegates: context.l10nDelegates,
                    supportedLocales: supportedLocales,
                    locale: const Locale('en'),
                    home: MigrationScreen(key: screenKey),
                  ),
                ),
              ),
            ),
          );
          for (var i = 0; i < 15; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
          await ProviderScope.containerOf(
            screenKey.currentContext!,
          ).read(lisoProvider.future);
        });
        await settle(tester);

        expect(find.byKey(const Key('migration.cloud_restore')), findsOneWidget);
        expect(find.byKey(const Key('migration.pro_claim')), findsOneWidget);

        // 1. Trigger Path 2: v1 Cloud Restore.
        await tapKey(tester, 'migration.cloud_restore');
        await tester.enterText(find.byType(TextField).first, _testMnemonic);
        await tester.pump();
        await tester.tap(find.byType(FilledButton).last);
        await settle(tester, rounds: 20);

        // Preview dialog should be open — confirm import.
        expect(find.byType(AdaptiveDialogSurface), findsOneWidget);
        await tester.tap(find.byType(FilledButton).last);
        await settle(tester, rounds: 15);

        // Legacy wallet notice dialog (seed item imported) — dismiss it.
        if (find.byType(AlertDialog).evaluate().isNotEmpty) {
          await tester.tap(find.byType(FilledButton).last);
          await settle(tester);
        }
        expect(
          liso.items.list().length + liso.items.list(trashed: true).length,
          greaterThan(0),
        );

        // 2. Trigger Path 4: Gumroad / v1 Pro Carry-Over.
        await tapKey(tester, 'migration.pro_claim');
        await enterKey(tester, 'migration.pro_claim.phrase', _testMnemonic);
        await enterKey(
          tester,
          'migration.pro_claim.gumroad',
          'GUMROAD-UI-KEY-999',
        );
        await tapKey(tester, 'migration.pro_claim.submit');
        await settle(tester, rounds: 15);

        expect(claimedViaUi, isTrue);
      },
    );
  });
}
