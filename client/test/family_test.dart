// SPDX-License-Identifier: AGPL-3.0-only
// Liso Families: plan parsing, the paywall's Premium / Families picker, the member view of the
// paywall, and the Family page (organizer, member, no family, invites for me, join).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso/features/cloud/cloud_plan.dart';
import 'package:liso/features/cloud/cloud_screens.dart';
import 'package:liso/features/cloud/family_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/ui/theme.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _premiumAnnual = BillingPlan(
  id: 'liso.pro.annual',
  period: PlanPeriod.annual,
  price: r'$19.99',
  amount: 19.99,
  currencyCode: 'USD',
);
const _premiumMonthly = BillingPlan(
  id: 'liso.pro.monthly',
  period: PlanPeriod.monthly,
  price: r'$2.99',
  amount: 2.99,
  currencyCode: 'USD',
);
const _famMonthly = BillingPlan(
  id: 'liso.families.monthly',
  period: PlanPeriod.monthly,
  tier: PlanTier.families,
  price: r'$3.99',
  amount: 3.99,
  currencyCode: 'USD',
);
const _famAnnual = BillingPlan(
  id: 'liso.families.annual',
  period: PlanPeriod.annual,
  tier: PlanTier.families,
  price: r'$39.99',
  amount: 39.99,
  currencyCode: 'USD',
);

class _Billing implements BillingService {
  _Billing([this.list = const [_premiumMonthly, _premiumAnnual]]);
  final List<BillingPlan> list;
  final bought = <BillingPlan>[];
  BillingStatus current = BillingStatus.none;

  @override
  bool get isMock => false;
  @override
  Future<List<BillingPlan>> plans() async => list;
  @override
  Future<BillingStatus> status() async => current;
  @override
  Future<BillingStatus> purchase(BillingPlan plan, {String? reason}) async {
    bought.add(plan);
    return current = BillingStatus(
      active: true,
      period: plan.period,
      tier: plan.tier,
    );
  }

  @override
  Future<BillingStatus> restore() async => current;
}

class _FakeFamilyApi implements FamilyApi {
  _FakeFamilyApi(this.state);
  FamilyState state;
  final calls = <String>[];

  @override
  ApiClient get api => throw UnimplementedError();
  @override
  Future<FamilyState> load() async => state;
  @override
  Future<FamilyInviteCreated> invite({String? lisoId}) async {
    calls.add('invite:${lisoId ?? '-'}');
    return const FamilyInviteCreated(code: 'FAM-ABCDE-FGHJK-LMNPQ');
  }

  Future<FamilyState> _rec(String c) async {
    calls.add(c);
    return state;
  }

  @override
  Future<FamilyState> join({String? code, String? inviteId}) =>
      _rec('join:${code ?? inviteId}');
  @override
  Future<FamilyState> decline(String inviteId) => _rec('decline:$inviteId');
  @override
  Future<FamilyState> revoke(String inviteId) => _rec('revoke:$inviteId');
  @override
  Future<FamilyState> remove(String accountId) => _rec('remove:$accountId');
  @override
  Future<FamilyState> leave() => _rec('leave');
  @override
  Future<FamilyState> end() => _rec('end');
}

Map<String, Object?> _ents(String plan, {Object? family, String? source}) => {
  'plan': plan,
  'premium': planIsPremium(plan),
  'source': source,
  'limits': {'storageBytes': 10 * 1024 * 1024 * 1024, 'maxVaults': 100},
  'family': family,
  'family_invites': 0,
  'usage': {'storage_used_bytes': 0, 'owned_vaults': 1},
};

FamilyState _organizerState({bool active = true}) => FamilyState.fromJson({
  'family': {
    'group_id': 'g1',
    'role': 'organizer',
    'organizer': {'account_id': 'org-account', 'liso_id': 'LISO-ORG'},
    'active': active,
    'max_accounts': 6,
    'seats_used': 3,
    'members': [
      {'account_id': 'org-account', 'liso_id': 'LISO-ORG', 'role': 'organizer'},
      {'account_id': 'mem-account', 'liso_id': 'LISO-MEM', 'role': 'member'},
    ],
    'invites': [
      {'invite_id': 'inv-1', 'invitee_liso_id': null, 'expires_at': 1},
    ],
  },
  'invites_for_me': <Object?>[],
  'can_organize': active,
  'max_accounts': 6,
});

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
          overrides: [lisoOrNullProvider.overrideWithValue(null), ...overrides],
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
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  group('plan info', () {
    test('families is Premium; a member has it through the family', () {
      expect(planIsPremium('families'), isTrue);
      final member = CloudPlanInfo.fromJson(
        _ents(
          'families',
          source: 'family',
          family: {
            'role': 'member',
            'organizer_liso_id': 'LISO-ORG',
            'active': true,
            'seats_used': 3,
            'members': 3,
            'max_accounts': 6,
          },
        ),
      );
      expect(member.isPremium, isTrue);
      expect(member.paid, isTrue);
      expect(member.viaFamily, isTrue);
      expect(member.family?.isOrganizer, isFalse);
      expect(member.family?.organizerLisoId, 'LISO-ORG');
      expect(member.family?.maxAccounts, 6);
      final organizer = CloudPlanInfo.fromJson(
        _ents('families', source: 'revenuecat'),
      );
      expect(organizer.viaFamily, isFalse);
      expect(organizer.family, isNull);
      expect(premiumFromCache('a:families', 'a'), isTrue);
    });

    test('FamilyState parses the server view', () {
      final s = _organizerState();
      expect(s.family?.isOrganizer, isTrue);
      expect(s.family?.members, hasLength(2));
      expect(s.family?.invites.single.inviteeLisoId, isNull);
      expect(s.canOrganize, isTrue);
    });
  });

  group('paywall', () {
    testWidgets('Premium / Families picker switches plans, benefit and table', (
      tester,
    ) async {
      final billing = _Billing(const [
        _premiumMonthly,
        _premiumAnnual,
        _famMonthly,
        _famAnnual,
      ]);
      await _pump(
        tester,
        const PaywallScreen(),
        overrides: [
          billingProvider.overrideWithValue(billing),
          cloudPlanProvider.overrideWith(
            (ref) async => CloudPlanInfo.fromJson(_ents('free')),
          ),
        ],
      );
      expect(find.byKey(const Key('paywall.tier')), findsOneWidget);
      expect(find.byKey(const Key('paywall.annual')), findsOneWidget);
      expect(find.byKey(const Key('paywall.families.annual')), findsNothing);
      expect(find.byKey(const Key('paywall.families_benefit')), findsNothing);
      await _tap(tester, find.byKey(ValueKey('segment.${PlanTier.families}')));
      expect(find.byKey(const Key('paywall.families.annual')), findsOneWidget);
      expect(find.byKey(const Key('paywall.families.monthly')), findsOneWidget);
      expect(find.byKey(const Key('paywall.annual')), findsNothing);
      expect(
        find.text('Up to 6 people, each with Premium'),
        findsAtLeastNWidgets(1),
      );
      await tester.ensureVisible(find.byKey(const Key('paywall.compare')));
      expect(find.text('Families'), findsAtLeastNWidgets(1));
      expect(find.text('Accounts'), findsOneWidget);
      // Families annual is preselected; buying it buys the families product.
      await _tap(tester, find.byKey(const Key('paywall.buy')));
      expect(billing.bought.single.id, 'liso.families.annual');
    });

    testWidgets('no picker when the store has no Families plans', (
      tester,
    ) async {
      await _pump(
        tester,
        const PaywallScreen(),
        overrides: [
          billingProvider.overrideWithValue(_Billing()),
          cloudPlanProvider.overrideWith(
            (ref) async => CloudPlanInfo.fromJson(_ents('free')),
          ),
        ],
      );
      expect(find.byKey(const Key('paywall.tier')), findsNothing);
      expect(find.byKey(const Key('paywall.annual')), findsOneWidget);
    });

    testWidgets('a family member sees their family, not a sale', (
      tester,
    ) async {
      await _pump(
        tester,
        const PaywallScreen(),
        overrides: [
          billingProvider.overrideWithValue(_Billing()),
          cloudPlanProvider.overrideWith(
            (ref) async => CloudPlanInfo.fromJson(
              _ents(
                'families',
                source: 'family',
                family: {
                  'role': 'member',
                  'organizer_liso_id': 'LISO-ORG',
                  'active': true,
                },
              ),
            ),
          ),
        ],
      );
      expect(find.byKey(const Key('paywall.family_member')), findsOneWidget);
      expect(find.byKey(const Key('paywall.buy')), findsNothing);
    });
  });

  group('Family page', () {
    List<Override> family(_FakeFamilyApi api) => [
      familyApiProvider.overrideWithValue(api),
      cloudPlanProvider.overrideWith((ref) async => null),
    ];

    testWidgets('organizer: members, remove, invites, revoke, family vault', (
      tester,
    ) async {
      final api = _FakeFamilyApi(_organizerState());
      await _pump(tester, const FamilyScreen(), overrides: family(api));
      expect(find.text('Your family'), findsOneWidget);
      expect(find.text('3 of 6 accounts, including invites'), findsOneWidget);
      expect(
        find.byKey(const Key('family.remove.mem-account')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('family.remove.org-account')), findsNothing);
      expect(find.byKey(const Key('family.invite.inv-1')), findsOneWidget);
      expect(find.text('3 spots left'), findsOneWidget);
      expect(find.byKey(const Key('family.vault')), findsOneWidget);
      // The danger zone sits at the end of the lazy list, below the fold on a phone.
      await tester.scrollUntilVisible(
        find.byKey(const Key('family.end')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('family.end')), findsOneWidget);
      expect(find.byKey(const Key('family.leave')), findsNothing);
      expect(find.byKey(const Key('family.join')), findsNothing);

      await _tap(tester, find.text('Withdraw'));
      expect(api.calls, ['revoke:inv-1']);
      await _tap(tester, find.byKey(const Key('family.invite_code')));
      expect(api.calls.last, 'invite:-');
      expect(find.text('FAM-ABCDE-FGHJK-LMNPQ'), findsOneWidget);
    });

    testWidgets('wide screens show two columns', (tester) async {
      final api = _FakeFamilyApi(_organizerState());
      await _pump(
        tester,
        const FamilyScreen(),
        overrides: family(api),
        size: const Size(1200, 900),
      );
      expect(find.byKey(const Key('family.wide')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('lapsed organizer: notice and renew, no new invites', (
      tester,
    ) async {
      final api = _FakeFamilyApi(_organizerState(active: false));
      await _pump(tester, const FamilyScreen(), overrides: family(api));
      expect(find.byKey(const Key('family.inactive')), findsOneWidget);
      expect(find.byKey(const Key('family.invite_code')), findsNothing);
      expect(find.byKey(const Key('family.vault')), findsNothing);
    });

    testWidgets('member: organizer named, leave, no management', (
      tester,
    ) async {
      final api = _FakeFamilyApi(
        FamilyState.fromJson({
          'family': {
            'role': 'member',
            'organizer': {'account_id': 'o', 'liso_id': 'LISO-ORG'},
            'active': true,
            'max_accounts': 6,
            'seats_used': 2,
            'members': [
              {'account_id': 'o', 'liso_id': 'LISO-ORG', 'role': 'organizer'},
              {'account_id': 'm', 'liso_id': 'LISO-MEM', 'role': 'member'},
            ],
            'invites': <Object?>[],
          },
          'invites_for_me': <Object?>[],
          'can_organize': false,
        }),
      );
      await _pump(tester, const FamilyScreen(), overrides: family(api));
      expect(find.textContaining('family'), findsWidgets);
      expect(find.byKey(const Key('family.leave')), findsOneWidget);
      expect(find.byKey(const Key('family.end')), findsNothing);
      expect(find.byKey(const Key('family.remove.m')), findsNothing);
      expect(find.byKey(const Key('family.invite_code')), findsNothing);
    });

    testWidgets('no family: get Liso Families, join with a code, accept', (
      tester,
    ) async {
      final api = _FakeFamilyApi(
        FamilyState.fromJson({
          'family': null,
          'invites_for_me': [
            {'invite_id': 'inv-9', 'organizer_liso_id': 'LISO-ORG'},
          ],
          'can_organize': false,
        }),
      );
      await _pump(tester, const FamilyScreen(), overrides: family(api));
      expect(find.byKey(const Key('family.get')), findsOneWidget);
      expect(find.byKey(const Key('family.join')), findsOneWidget);
      expect(find.byKey(const Key('family.invite_code')), findsNothing);
      await _tap(tester, find.byKey(const Key('family.accept.inv-9')));
      expect(api.calls, ['join:inv-9']);
    });

    testWidgets('organizer without a family yet can invite', (tester) async {
      final api = _FakeFamilyApi(
        FamilyState.fromJson({'family': null, 'can_organize': true}),
      );
      await _pump(tester, const FamilyScreen(), overrides: family(api));
      expect(find.byKey(const Key('family.invite_liso_id')), findsOneWidget);
      expect(find.text('5 spots left'), findsOneWidget);
      expect(find.byKey(const Key('family.get')), findsNothing);
    });
  });
}
