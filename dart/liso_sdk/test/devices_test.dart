// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  group('DeviceDetails', () {
    test('round-trips and trims', () {
      final d = DeviceDetails.fromJson({
        'model': '  iPhone 16 Pro ',
        'manufacturer': 'Apple',
        'os': 'iOS',
        'os_version': '26.1',
        'app_version': '2.1.0',
        'app_build': '74',
        'form_factor': 'phone',
        'added_via': 'pairing',
        'updated_at': 5,
        'unknown': 'ignored',
        'locale': '',
      });
      expect(d.model, 'iPhone 16 Pro');
      expect(d.locale, isNull);
      expect(d.addedVia, DeviceAddedVia.pairing);
      expect(d.osLabel, 'iOS 26.1');
      expect(d.appLabel, '2.1.0 (74)');
      expect(d.modelLabel, 'Apple iPhone 16 Pro');
      expect(DeviceDetails.fromJson(d.toJson()).toJson(), d.toJson());
    });

    test('caps long values and ignores non-strings', () {
      final d = DeviceDetails.fromJson({'model': 'x' * 500, 'os': 42});
      expect(d.model!.length, 128);
      expect(d.os, isNull);
    });

    test('does not repeat a manufacturer already in the model', () {
      expect(
        const DeviceDetails(
          model: 'Google Pixel 9',
          manufacturer: 'Google',
        ).modelLabel,
        'Google Pixel 9',
      );
    });
  });

  group('DeviceService details and names', () {
    test('publishes encrypted details once per change', () async {
      final liso = await openLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw-12345678');
      const d = DeviceDetails(model: 'Pixel 9', os: 'Android', osVersion: '16');
      expect(await liso.devices.publishDetails(d), isTrue);
      expect(await liso.devices.publishDetails(d), isFalse);
      final stored = liso.devices.detailsOf(liso.deviceId)!;
      expect(stored.model, 'Pixel 9');
      expect(stored.addedVia, DeviceAddedVia.created);
      expect(stored.updatedAt, isNotNull);
      expect(
        await liso.devices.publishDetails(
          const DeviceDetails(model: 'Pixel 9', os: 'Android', osVersion: '17'),
        ),
        isTrue,
      );
      expect(liso.devices.detailsOf(liso.deviceId)!.osVersion, '17');
    });

    test('details live in the encrypted settings record', () async {
      final liso = await openLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw-12345678');
      await liso.devices.publishDetails(
        const DeviceDetails(model: 'Unmistakable-Model-Name'),
      );
      final raw = await liso.store.record(
        liso.personalVaultId,
        LisoSingletonRecordIds.settings,
      );
      expect(raw?.ciphertext, isNotNull);
      expect(
        String.fromCharCodes(raw!.ciphertext ?? const []),
        isNot(contains('Unmistakable-Model-Name')),
      );
    });

    test('renames and clears a name, keeping other prefs', () async {
      final liso = await openLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw-12345678');
      await liso.travelMode.enable();
      await liso.devices.rename(liso.deviceId, '  Work laptop  ');
      expect(liso.devices.labelOf(liso.deviceId), 'Work laptop');
      expect(liso.travelMode.isEnabled, isTrue);
      await liso.devices.rename(liso.deviceId, 'x' * 100);
      expect(
        liso.devices.labelOf(liso.deviceId)!.length,
        DeviceService.maxLabelLength,
      );
      await liso.devices.rename(liso.deviceId, '   ');
      expect(liso.devices.labelOf(liso.deviceId), isNull);
    });
  });

  test('display name skips generic enrollment names', () {
    DeviceInfo info(String? name) => DeviceInfo.fromJson({
      'device_id': 'd',
      'device_pubkey': 'k',
      'pq_device_pubkey': 'p',
      'platform': 'ios',
      'name': name,
      'created_at': 1,
      'last_seen_at': null,
      'revoked_at': null,
      'statement': {
        'account_id': 'a',
        'device_id': 'd',
        'device_pubkey': 'k',
        'pq_device_pubkey': 'p',
        'platform': 'ios',
        'created_at': 1,
      },
      'identity_signature': 's',
      'pq_identity_signature': 's',
    });
    const x = DeviceDetails(model: 'iPhone 16 Pro', manufacturer: 'Apple');
    AccountDevice dev(String? n, {String? label}) => AccountDevice(
      info(n),
      isThisDevice: false,
      verified: true,
      details: x,
      label: label,
    );
    expect(dev('localhost').displayName, 'Apple iPhone 16 Pro');
    expect(dev('Olivers-MacBook.local').displayName, 'Olivers-MacBook.local');
    expect(dev('localhost', label: 'Mine').displayName, 'Mine');
    expect(dev(null).displayName, 'Apple iPhone 16 Pro');
  });
}
