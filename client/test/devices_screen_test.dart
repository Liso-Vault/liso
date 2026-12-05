// SPDX-License-Identifier: AGPL-3.0-only
// Devices screen: the list row and the detail sheet show what the server and the device
// itself report, and the user-agent parsing for the web app.
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/device_details.dart';
import 'package:liso/features/devices/devices_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _pub = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8';

AccountDevice _device({
  bool online = false,
  bool revoked = false,
  DeviceDetails? details,
  String? label,
  DeviceNetwork? last,
  DeviceNetwork? first,
}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  const id = '0190a5b0-0000-7000-8000-000000000001';
  final st = DeviceStatement(
    accountId: '0190a5b0-0000-7000-8000-000000000000',
    deviceId: id,
    devicePubkey: _pub,
    pqDevicePubkey: 'pq',
    platform: DevicePlatform.ios,
    createdAt: now - 86400000,
    nameValue: 'localhost',
  );
  return AccountDevice(
    DeviceInfo(
      deviceId: id,
      devicePubkey: _pub,
      pqDevicePubkey: 'pq',
      platform: DevicePlatform.ios,
      nameValue: 'localhost',
      createdAt: now - 86400000,
      lastSeenAt: now - 2 * 3600000,
      revokedAt: revoked ? now - 1000 : null,
      statement: st,
      identitySignature: 'sig',
      pqIdentitySignature: 'pqsig',
      firstNetwork: first,
      lastNetwork: last,
      online: online,
    ),
    isThisDevice: false,
    verified: true,
    pqVerified: true,
    details: details,
    label: label,
  );
}

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.binding.setSurfaceSize(const Size(420, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  SharedPreferences.setMockInitialValues({});
  await initLocalization(quiet: true);
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: ProviderScope(
          child: Builder(
            builder: (c) => MaterialApp(
              localizationsDelegates: c.l10nDelegates,
              supportedLocales: supportedLocales,
              locale: c.l10nLocale,
              home: Scaffold(body: SingleChildScrollView(child: child)),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await tester.pump();
}

const _iphone = DeviceDetails(
  manufacturer: 'Apple',
  model: 'iPhone 16 Pro',
  os: 'iOS',
  osVersion: '26.1',
  appVersion: '2.1.0',
  appBuild: '74',
  formFactor: 'phone',
  locale: 'pt-PT',
  timeZone: 'WET',
  addedVia: DeviceAddedVia.pairing,
);

void main() {
  testWidgets('row shows model, OS, activity and place', (tester) async {
    await _pump(
      tester,
      DeviceRow(
        device: _device(
          details: _iphone,
          last: const DeviceNetwork(
            ip: '203.0.113.x',
            city: 'Lisbon',
            region: 'Lisbon',
            country: 'PT',
            network: 'Example Telecom',
            at: 1,
          ),
        ),
      ),
    );
    expect(find.text('Apple iPhone 16 Pro'), findsOneWidget);
    expect(
      find.textContaining('Apple iPhone 16 Pro · iOS 26.1'),
      findsOneWidget,
    );
    expect(find.textContaining('Active 2 hours ago'), findsOneWidget);
    expect(find.textContaining('Lisbon, PT'), findsOneWidget);
  });

  testWidgets('row prefers the user name and says online', (tester) async {
    await _pump(
      tester,
      DeviceRow(
        device: _device(details: _iphone, label: 'My phone', online: true),
      ),
    );
    expect(find.text('My phone'), findsOneWidget);
    expect(find.textContaining('Online now'), findsOneWidget);
  });

  testWidgets('detail sheet lists every known detail', (tester) async {
    await _pump(
      tester,
      DeviceDetailsView(
        device: _device(
          details: _iphone,
          label: 'My phone',
          last: const DeviceNetwork(
            ip: '2001:db8:1234::/48',
            city: 'Berlin',
            region: null,
            country: 'DE',
            network: 'Example ISP',
            at: 2000,
          ),
          first: const DeviceNetwork(
            ip: '203.0.113.x',
            city: 'Lisbon',
            region: null,
            country: 'PT',
            network: null,
            at: 1000,
          ),
        ),
        onRename: () {},
        onRevoke: () {},
      ),
    );
    for (final s in [
      'Apple iPhone 16 Pro',
      'iOS 26.1',
      '2.1.0 (74)',
      'pt-PT',
      'WET',
      'localhost',
      'Approved with a QR code',
      '2001:db8:1234::/48',
      '203.0.113.x',
      'Example ISP',
      'Verified (classical and post-quantum)',
      '0190a5b0-0000-7000-8000-000000000001',
    ]) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
    expect(find.text('Latest Connection'), findsOneWidget);
    expect(find.text('First Sign-In'), findsOneWidget);
    expect(find.textContaining('Berlin, DE'), findsOneWidget);
    expect(find.byKey(const Key('device.rename')), findsOneWidget);
    expect(find.byKey(const Key('device.revoke')), findsOneWidget);
  });

  testWidgets('detail sheet without reported details explains why', (
    tester,
  ) async {
    await _pump(tester, DeviceDetailsView(device: _device(revoked: true)));
    expect(
      find.textContaining("hasn't shared its model"),
      findsOneWidget,
    );
    expect(find.byKey(const Key('device.revoke')), findsNothing);
  });

  test('country flag and place', () {
    expect(countryFlag('pt'), '🇵🇹');
    expect(countryFlag('XX'), '');
    expect(countryFlag(null), '');
    expect(
      networkPlace(
        const DeviceNetwork(
          ip: null,
          city: 'Lisbon',
          region: 'Lisbon',
          country: 'PT',
          network: null,
          at: 0,
        ),
      ),
      '🇵🇹 Lisbon, PT',
    );
    expect(networkPlace(null), isNull);
  });

  test('user agent parsing', () {
    const mac =
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.6778.86 Safari/537.36';
    expect(parseUserAgentOs(mac), ('macOS', '10.15.7'));
    expect(parseBrowserVersion(BrowserName.chrome, mac), '131.0');
    const iphone =
        'Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 '
        '(KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1';
    expect(parseUserAgentOs(iphone), ('iOS', '18.1'));
    expect(parseBrowserVersion(BrowserName.safari, iphone), '18.1');
    const android =
        'Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
    expect(parseUserAgentOs(android), ('Android', '15'));
    const firefox =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0';
    expect(parseUserAgentOs(firefox), ('Windows', null));
    expect(parseBrowserVersion(BrowserName.firefox, firefox), '133.0');
    const edge =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
        'Chrome/131.0.0.0 Safari/537.36 Edg/131.0.2903.70';
    expect(parseBrowserVersion(BrowserName.edge, edge), '131.0');
  });
}
