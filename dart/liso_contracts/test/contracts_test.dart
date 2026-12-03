import 'dart:convert';
import 'dart:io';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:test/test.dart';

Map<String, Object?> _readJson(String name) =>
    jsonDecode(File('test/fixtures/$name').readAsStringSync()) as Map<String, Object?>;

void main() {
  group('shared fixtures round-trip', () {
    final samples = _readJson('samples.json');
    final valid = samples['valid']! as Map<String, Object?>;
    for (final entry in valid.entries) {
      test(entry.key, () {
        final decode = contractDecoders[entry.key];
        expect(decode, isNotNull, reason: 'decoder for ${entry.key}');
        for (final sample in entry.value! as List<Object?>) {
          final model = decode!(sample);
          final back = jsonDecode(jsonEncode(encodeContract(model)));
          expect(back, equals(sample));
        }
      });
    }
  });

  group('rejects malformed shapes', () {
    test('unknown union discriminator', () {
      expect(
        () => WsClientMessage.fromJson({'type': 'subscribe'}),
        throwsFormatException,
      );
    });
    test('wrong const value', () {
      expect(
        () => SessionResponse.fromJson({
          'access_token': 'x' * 20,
          'token_type': 'Basic',
          'expires_at': 1,
          'account_id': 'a',
          'device_id': 'b',
        }),
        throwsFormatException,
      );
    });
    test('unknown enum value', () {
      expect(() => VaultRole.fromJson('boss'), throwsFormatException);
    });
  });

  test('sealed unions dispatch to typed events', () {
    final msg = WsServerMessage.fromJson({
      'type': 'device_revoked',
      'device_id': '5f0c6a1e-2b3d-4c5e-9f60-718293a4b5c6',
      'revoked_at': 1,
    });
    expect(msg, isA<DeviceRevokedEvent>());
    expect(msg.type, 'device_revoked');
  });

  group('canonical signing bytes', () {
    final cases = jsonDecode(File('test/fixtures/canonical.json').readAsStringSync()) as List<Object?>;
    for (final (i, c) in cases.indexed) {
      final m = c! as Map<String, Object?>;
      test('vector $i (${m['purpose']})', () {
        expect(signingString(m['purpose']! as String, m['statement']), m['expected']);
      });
    }
    test('base64url', () {
      expect(toB64Url([0, 251, 255, 1, 2]), 'APv_AQI');
      expect(fromB64Url('APv_AQI'), [0, 251, 255, 1, 2]);
    });
    test('model toJson feeds canonicalJson for statements', () {
      const s = AuthStatement(
        challenge: 'abc',
        accountId: '0193a5b2-7c1e-7d3f-8a4b-1c2d3e4f5a6b',
        deviceId: '5f0c6a1e-2b3d-4c5e-9f60-718293a4b5c6',
      );
      expect(
        canonicalJson(s.toJson()),
        '{"account_id":"0193a5b2-7c1e-7d3f-8a4b-1c2d3e4f5a6b","challenge":"abc",'
        '"device_id":"5f0c6a1e-2b3d-4c5e-9f60-718293a4b5c6"}',
      );
    });
  });

  test('endpoint paths', () {
    expect(LisoEndpoints.meta, '/v1/meta');
    expect(LisoEndpoints.vaultMutations('v1'), '/v1/vaults/v1/mutations');
    expect(LisoLimits.filePartBytes, 8 * 1024 * 1024);
    expect(LisoWsClose.deviceRevoked, 4001);
  });
}
