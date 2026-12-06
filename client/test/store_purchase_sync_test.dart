import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso/features/cloud/cloud_plan.dart';

class _Store extends MockBilling {
  _Store({required this.active});
  final bool active;
  int checks = 0;

  @override
  Future<BillingStatus> status() async {
    checks++;
    return active
        ? const BillingStatus(active: true, period: PlanPeriod.lifetime)
        : BillingStatus.none;
  }
}

void main() {
  const account = 'acct-1';
  final trial = <String, dynamic>{'plan': 'trial'};
  final lifetime = <String, dynamic>{'plan': 'lifetime'};

  setUp(resetStoreSyncThrottle);

  test('syncs when the store has a purchase the server lacks', () async {
    var calls = 0;
    final r = await reconcileStorePurchase(
      server: trial,
      accountId: account,
      store: _Store(active: true),
      sync: () async {
        calls++;
        return {'synced': 1, 'entitlements': lifetime};
      },
    );
    expect(r['plan'], 'lifetime');
    expect(calls, 1);
  });

  test('no sync when the server already has a paid plan', () async {
    final store = _Store(active: true);
    final r = await reconcileStorePurchase(
      server: lifetime,
      accountId: account,
      store: store,
      sync: () => fail('should not sync'),
    );
    expect(r['plan'], 'lifetime');
    expect(store.checks, 0);
  });

  test('no sync without store billing or without a store purchase', () async {
    expect(
      (await reconcileStorePurchase(
        server: trial,
        accountId: account,
        store: null,
        sync: () => fail('should not sync'),
      ))['plan'],
      'trial',
    );
    expect(
      (await reconcileStorePurchase(
        server: trial,
        accountId: account,
        store: _Store(active: false),
        sync: () => fail('should not sync'),
      ))['plan'],
      'trial',
    );
  });

  test(
    'keeps the server plan when the sync fails, and waits before retrying',
    () async {
      var t = DateTime(2026, 12, 6, 4);
      var calls = 0;
      Future<Map<String, dynamic>> run() => reconcileStorePurchase(
        server: trial,
        accountId: account,
        store: _Store(active: true),
        now: () => t,
        sync: () async {
          calls++;
          throw Exception('offline');
        },
      );
      expect((await run())['plan'], 'trial');
      expect((await run())['plan'], 'trial');
      expect(calls, 1);
      t = t.add(storeSyncInterval);
      await run();
      expect(calls, 2);
    },
  );
}
