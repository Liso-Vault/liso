// SPDX-License-Identifier: AGPL-3.0-only
// Liso Cloud plans (PLAN D3): Free / trial / Premium / Lifetime parsing, the server's quota
// reasons, the Premium gate (2FA codes, Password Health) and the Free plan on the Cloud page.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso/features/cloud/cloud_plan.dart';
import 'package:liso/features/cloud/cloud_screens.dart';
import 'package:liso/features/devices/devices_screen.dart' show devicesProvider;
import 'package:liso/features/health/health_screen.dart';
import 'package:liso/features/vault/field_views.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/ui/theme.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _gib = 1024 * 1024 * 1024;

Map<String, Object?> _free({int storageUsed = 0, int ownedVaults = 1}) => {
  'plan': 'free',
  'premium': false,
  'source': null,
  'expires_at': null,
  'trial_ends_at': 1,
  'limits': {
    'writes': true,
    'premium': false,
    'maxVaults': 2,
    'maxMembersPerVault': 1,
    'storageBytes': 0,
    'maxUploadBytes': 0,
    'dailyMutations': 10000,
    'dailyRecordBytes': 64 * 1024 * 1024,
  },
  'usage': {
    'storage_used_bytes': storageUsed,
    'owned_vaults': ownedVaults,
    'mutations_today': 0,
    'record_bytes_today': 0,
  },
};

LisoApiException _quota(String reason, [String message = 'limit']) =>
    LisoApiException(
      status: 402,
      code: null,
      wireCode: 'quota_exceeded',
      message: message,
      details: {'reason': reason, 'plan': 'free'},
    );

/// Pumps [child] with English strings and the given overrides.
Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  List<Override> overrides = const [],
  Size size = const Size(420, 900),
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await initLocalization(quiet: true);
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: ProviderScope(
          overrides: overrides,
          child: Builder(
            builder: (context) => MaterialApp(
              theme: buildTheme(null, brightness: Brightness.light),
              localizationsDelegates: context.l10nDelegates,
              supportedLocales: supportedLocales,
              locale: context.l10nLocale,
              home: child,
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
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  group('plan info', () {
    test('Free: limits, usage and no Premium', () {
      final info = CloudPlanInfo.fromJson(
        _free(storageUsed: 3 * _gib, ownedVaults: 4),
      );
      expect(info.plan, 'free');
      expect(info.isFree, isTrue);
      expect(info.isPremium, isFalse);
      expect(info.paid, isFalse);
      expect(info.maxVaults, 2);
      expect(info.maxMembersPerVault, 1);
      expect(info.storageLimitBytes, 0);
      expect(info.storageUsedBytes, 3 * _gib);
      expect(info.ownedVaults, 4);
      // Over the limit after a downgrade: new vaults and members are refused.
      expect(info.vaultLimitReached(4), isTrue);
      expect(info.vaultLimitReached(1), isFalse);
      expect(info.memberLimitReached(0), isFalse);
      expect(info.memberLimitReached(1), isTrue);
    });

    test(
      'trial, Premium and Lifetime are Premium; premium falls back to plan',
      () {
        for (final p in ['trial', 'pro', 'lifetime']) {
          expect(
            CloudPlanInfo.fromJson({'plan': p}).isPremium,
            isTrue,
            reason: p,
          );
        }
        expect(CloudPlanInfo.fromJson({'plan': 'none'}).isPremium, isFalse);
        expect(
          CloudPlanInfo.fromJson({
            'plan': 'pro',
            'limits': {'maxMembersPerVault': 9007199254740991},
          }).memberLimitReached(500),
          isFalse,
        );
        // Unknown limits never pre-empt the server.
        const unknown = CloudPlanInfo(plan: 'free');
        expect(unknown.vaultLimitReached(99), isFalse);
        expect(unknown.memberLimitReached(99), isFalse);
      },
    );
  });

  group('quota reasons', () {
    test('server reason codes map to paywall reasons', () {
      expect(paywallReasonFor(_quota('storage_limit')), PaywallReason.storage);
      expect(
        paywallReasonFor(_quota('file_too_large')),
        PaywallReason.fileSize,
      );
      expect(paywallReasonFor(_quota('needs_plan_files')), PaywallReason.files);
      expect(paywallReasonFor(_quota('vault_limit')), PaywallReason.vaults);
      expect(
        paywallReasonFor(_quota('needs_plan_sharing')),
        PaywallReason.sharing,
      );
      expect(paywallReasonFor(_quota('needs_plan')), PaywallReason.needsPlan);
      // Not the caller's plan to fix, or resets on its own: no paywall.
      expect(paywallReasonFor(_quota('owner_needs_plan_sharing')), isNull);
      expect(paywallReasonFor(_quota('owner_plan_inactive')), isNull);
      expect(paywallReasonFor(_quota('daily_limit')), isNull);
    });

    test('every reason has its own message key', () {
      expect(paywallReasonKey(PaywallReason.sharing), 'paywall_reason_sharing');
      expect(paywallReasonKey(PaywallReason.totp), 'paywall_reason_totp');
      expect(paywallReasonKey(PaywallReason.health), 'paywall_reason_health');
      expect(paywallReasonKey(PaywallReason.files), 'paywall_reason_files');
      expect(PaywallReason.parse('totp'), PaywallReason.totp);
    });
  });

  group('premium gate', () {
    test('ungated without Liso Cloud billing (device-only, self-hosted)', () {
      final c = ProviderContainer(
        overrides: [billingProvider.overrideWithValue(null)],
      );
      addTearDown(c.dispose);
      expect(c.read(premiumProvider), isTrue);
    });

    test('follows the server plan on Liso Cloud', () async {
      for (final (json, want) in [
        (_free(), false),
        (<String, Object?>{'plan': 'trial', 'premium': true}, true),
        (<String, Object?>{'plan': 'lifetime', 'premium': true}, true),
      ]) {
        final c = ProviderContainer(
          overrides: [
            billingProvider.overrideWithValue(MockBilling()),
            cloudPlanProvider.overrideWith(
              (ref) async => CloudPlanInfo.fromJson(json),
            ),
          ],
        );
        addTearDown(c.dispose);
        final sub = c.listen(premiumProvider, (_, _) {});
        await c.read(cloudPlanProvider.future);
        expect(sub.read(), want, reason: '${json['plan']}');
      }
    });

    test(
      'unknown plan fails open; a cached Free plan of this account stays Free',
      () {
        expect(premiumFromCache('', 'acc'), isTrue);
        expect(premiumFromCache('acc:free', 'acc'), isFalse);
        expect(premiumFromCache('acc:pro', 'acc'), isTrue);
        expect(premiumFromCache('other:free', 'acc'), isTrue);
      },
    );
  });

  group('locked Premium features', () {
    const v = TotpValue(
      secret: 'JBSWY3DPEHPK3PXP',
      algorithm: OtpAlgorithm.sha1,
      digits: 6,
      period: 30,
    );

    testWidgets('Free: a 2FA field keeps its row but shows no code', (
      tester,
    ) async {
      await _pump(
        tester,
        const Scaffold(
          body: TotpTile(label: 'Example', value: v),
        ),
        overrides: [premiumProvider.overrideWithValue(false)],
      );
      expect(find.byKey(const Key('otp.locked')), findsOneWidget);
      expect(find.text('Upgrade to see codes'), findsOneWidget);
      // A blurred placeholder, never the real code.
      expect(find.byKey(const Key('otp.blurred')), findsOneWidget);
      final code = TotpTile.group(Otp.totp(v));
      expect(find.text(code), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Free: Password Health shows on-device counts, no items', (
      tester,
    ) async {
      const report = HealthReport(
        itemsChecked: 3,
        issues: [
          HealthIssue(
            kind: HealthIssueKind.reused,
            vaultId: 'v',
            itemId: 'a',
            title: 'A',
          ),
          HealthIssue(
            kind: HealthIssueKind.reused,
            vaultId: 'v',
            itemId: 'b',
            title: 'B',
          ),
          HealthIssue(
            kind: HealthIssueKind.weak,
            vaultId: 'v',
            itemId: 'a',
            title: 'A',
          ),
        ],
        reuseGroups: [],
      );
      await _pump(
        tester,
        const HealthScreen(),
        overrides: [
          premiumProvider.overrideWithValue(false),
          healthReportProvider.overrideWithValue(report),
        ],
      );
      expect(find.byKey(const Key('health.locked')), findsOneWidget);
      expect(find.text('2 items need attention'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('health.locked.reused')),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('health.locked.weak')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      // Item titles stay Premium.
      expect(find.text('A'), findsNothing);
      expect(find.byKey(const Key('health.score')), findsNothing);
    });

    testWidgets(
      'Free: Password Health with nothing found shows locked categories',
      (tester) async {
        await _pump(
          tester,
          const HealthScreen(),
          overrides: [premiumProvider.overrideWithValue(false)],
        );
        expect(find.byKey(const Key('health.locked')), findsOneWidget);
        expect(find.text('Password Health is part of Premium'), findsOneWidget);
        expect(find.byKey(const Key('health.upgrade')), findsOneWidget);
        expect(find.byKey(const Key('health.score')), findsNothing);
      },
    );
  });

  group('Cloud page', () {
    testWidgets('Free: plan name, usage against limits, upgrade, comparison', (
      tester,
    ) async {
      await _pump(
        tester,
        const CloudAccountScreen(),
        overrides: [
          billingProvider.overrideWithValue(MockBilling()),
          billingStatusProvider.overrideWith((ref) async => BillingStatus.none),
          cloudPlanProvider.overrideWith(
            (ref) async => CloudPlanInfo.fromJson(_free()),
          ),
          devicesProvider.overrideWith((ref) async => const <AccountDevice>[]),
        ],
      );
      expect(find.text('Liso Cloud Free'), findsOneWidget);
      expect(find.text('1 of 2 vaults'), findsOneWidget);
      expect(find.text('Encrypted files come with Premium'), findsOneWidget);
      expect(find.byKey(const Key('cloud.storage_bar')), findsNothing);
      expect(find.text('Upgrade to Premium'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('paywall.compare')));
      expect(find.text('Free vs Premium'), findsOneWidget);
      expect(find.text('You + 1'), findsOneWidget);
    });
  });
}
