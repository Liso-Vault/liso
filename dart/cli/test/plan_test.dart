// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_cli/liso_cli.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoKdfConfig;
import 'package:test/test.dart';

import 'mcp_support.dart';
import 'support.dart';

/// Liso Cloud Free gating (like Bitwarden): TOTP codes, Password Health and breach checks are
/// Premium; TOTP seeds can still be stored; device-only and self-hosted accounts are never gated.
void main() {
  Future<Map<String, Object?>?> Function() plan(String id) =>
      () async => {'plan': id};

  group('PlanGate', () {
    test('parses plan ids defensively', () {
      expect(PlanGate.parse({'plan': 'free'}), PlanStatus.free);
      expect(PlanGate.parse({'plan': 'none'}), PlanStatus.free);
      expect(PlanGate.parse({'plan': 'trial'}), PlanStatus.premium);
      expect(PlanGate.parse({'plan': 'PRO'}), PlanStatus.premium);
      expect(PlanGate.parse({'plan': 'lifetime'}), PlanStatus.premium);
      expect(PlanGate.parse({'plan': 'families'}), PlanStatus.premium);
      expect(
        PlanGate.parse({
          'plan': {'id': 'free'},
        }),
        PlanStatus.free,
      );
      expect(PlanGate.parse({'plan_id': 'free'}), PlanStatus.free);
      expect(PlanGate.parse({'plan': 42}), PlanStatus.unknown);
      expect(PlanGate.parse({'plan': 'enterprise-x'}), PlanStatus.unknown);
      expect(PlanGate.parse(null), PlanStatus.unknown);
    });

    test('free is gated; unknown, offline and device-only fail open; the answer is cached', () async {
      var calls = 0;
      final free = PlanGate(
        () => null,
        fetch: () async {
          calls++;
          return {'plan': 'free'};
        },
      );
      await expectLater(free.requireTotp(), throwsA(isA<PremiumRequired>()));
      await expectLater(free.requireHealth(), throwsA(isA<PremiumRequired>()));
      expect(calls, 1);
      final offline = PlanGate(
        () => null,
        fetch: () async => throw const SocketException('offline'),
      );
      await offline.requireTotp();
      await offline.requireHealth();
      expect(await offline.status(), PlanStatus.unknown);
      expect(
        await PlanGate(() => null).status(),
        PlanStatus.notGated,
        reason: 'device-only',
      );
      expect(
        totpPremiumMessage,
        '2FA codes need Liso Premium (lisovault.com/pricing)',
      );
    });
  });

  group('MCP', () {
    late McpFixture fx;
    late Directory tmp;
    setUp(() async {
      fx = McpFixture();
      await fx.setUp();
      tmp = await Directory.systemTemp.createTemp('liso-plan-');
    });
    tearDown(() async {
      await fx.tearDown();
      await tmp.delete(recursive: true);
    });

    Future<McpClient> client(
      String planId, {
      http.Client Function()? httpClient,
      bool exec = false,
    }) async {
      final c = McpClient(
        fixture: fx,
        auditPath: '${tmp.path}/audit.jsonl',
        profile: McpProfile(name: 'p', approval: ApprovalMode.none, exec: exec),
        plan: PlanGate(() => fx.liso, fetch: plan(planId)),
        httpClient: httpClient,
        childEnvironment: {'PATH': '/usr/bin:/bin'},
      );
      await c.initialize();
      return c;
    }

    test(
      'free: no TOTP codes, health or breach checks; other reads work',
      () async {
        var hibp = 0;
        final mock = MockClient((_) async {
          hibp++;
          return http.Response('', 200);
        });
        final c = await client('free', httpClient: () => mock);
        final t = await c.call('get_totp', {'item': fx.ids['totp']});
        expect(t.errorCode, 'premium_required');
        expect(t.text, '2FA codes need Liso Premium (lisovault.com/pricing)');
        expect(
          (await c.call('get_secret', {
            'item': fx.ids['totp'],
            'field': 'totp',
          })).errorCode,
          'premium_required',
        );
        final item = await c.call('get_item', {
          'item': fx.ids['totp'],
          'include_secrets': true,
        });
        final fields = <Object?, Map<Object?, Object?>>{
          for (final f in item.data['fields']! as List) (f as Map)['key']: f,
        };
        expect(fields['totp']!['value'], isNull);
        expect(fields['totp']!['value_hidden'], totpPremiumMessage);
        expect(fields['password']!['value'], 'totp-pass');
        expect(
          (await c.call('get_secret', {'item': fx.ids['totp']})).data['value'],
          'totp-pass',
        );
        expect((await c.call('health_report')).errorCode, 'premium_required');
        expect(
          (await c.call('check_breach', {'item': fx.ids['db']})).errorCode,
          'premium_required',
        );
        expect(hibp, 0, reason: 'nothing is sent before the gate');
        await c.close();
        expect(
          readAudit('${tmp.path}/audit.jsonl'),
          contains('"reason":"premium_required"'),
        );
      },
    );

    test(
      'free: run_with_secrets refuses TOTP references before asking',
      () async {
        if (Platform.isWindows) return;
        final c = await client('free', exec: true);
        final r = await c.call('run_with_secrets', {
          'command': ['/bin/echo'],
          'env': {'X': 'liso://With TOTP/totp'},
        });
        expect(r.errorCode, 'premium_required');
        expect(
          (await c.call('run_with_secrets', {
            'command': ['/bin/echo'],
            'env': {'X': 'liso://With TOTP/password'},
          })).isError,
          isFalse,
        );
        await c.close();
      },
    );

    test('pro and trial are not gated', () async {
      for (final id in ['pro', 'trial', 'lifetime', 'families']) {
        final c = await client(id);
        expect(
          (await c.call('get_totp', {'item': fx.ids['totp']})).data['code'],
          matches(RegExp(r'^\d{6}$')),
          reason: id,
        );
        expect((await c.call('health_report')).isError, isFalse, reason: id);
        await c.close();
      }
    });
  });

  group('CLI', () {
    late CliHome home;
    setUp(() async {
      home = await CliHome.create();
      await home.init(password: 'pw');
      final r = await home.run([
        'create', 'item', '--title', 'Two', '--secret', 'password=two-pw', //
        '--field', 'totp=otpauth://totp/X:me?secret=JBSWY3DPEHPK3PXP&issuer=X',
      ]);
      expect(r.code, 0, reason: '$r');
    });
    tearDown(() => home.dispose());

    CliOverrides o(String id, {http.Client? client}) => CliOverrides(
      kdf: LisoKdfConfig.testing,
      entitlements: plan(id),
      httpClient: client,
    );

    test('free: get totp and get exposed need Premium; get field shows the stored seed', () async {
      final t = await home.run(['get', 'totp', 'Two'], overrides: o('free'));
      expect(t.code, ExitCodes.denied, reason: '$t');
      expect(
        t.err,
        contains('2FA codes need Liso Premium (lisovault.com/pricing)'),
      );
      final j = await home.run([
        '--json',
        'get',
        'totp',
        'Two',
      ], overrides: o('free'));
      expect(jsonDecode(j.out), {
        'error': {'exit_code': 8, 'message': totpPremiumMessage},
      });
      final f = await home.run([
        '--raw',
        'get',
        'field',
        'Two',
        'totp',
      ], overrides: o('free'));
      expect(f.code, 0, reason: '$f');
      expect(f.out, contains('otpauth://totp/'));
      expect(f.out, contains('JBSWY3DPEHPK3PXP'));
      final e = await home.run(['get', 'exposed', 'Two'], overrides: o('free'));
      expect(e.code, ExitCodes.denied);
      expect(e.err, contains('Liso Premium'));
      expect(
        (await home.run([
          'get',
          'password',
          'Two',
        ], overrides: o('free'))).out.trim(),
        'two-pw',
      );
    });

    test('free: liso run and inject refuse TOTP codes', () async {
      if (Platform.isWindows) return;
      final r = await home.run(
        ['run', '--env', 'C=liso://Two/totp', '--', '/bin/echo', 'x'],
        overrides: CliOverrides(
          kdf: LisoKdfConfig.testing,
          entitlements: plan('free'),
          childEnvironment: const {},
        ),
      );
      expect(r.code, ExitCodes.denied, reason: '$r');
      final i = await home.run(
        ['inject'],
        input: ['{{ liso://Two/totp }}'],
        overrides: o('free'),
      );
      expect(i.code, ExitCodes.denied);
      final ok = await home.run(
        ['inject'],
        input: ['{{ liso://Two/password }}'],
        overrides: o('free'),
      );
      expect(ok.out.trim(), 'two-pw');
    });

    test('premium, unknown and device-only accounts get codes', () async {
      for (final ov in [
        o('pro'),
        o('mystery'),
        const CliOverrides(kdf: LisoKdfConfig.testing),
      ]) {
        final t = await home.run(['get', 'totp', 'Two'], overrides: ov);
        expect(t.code, 0, reason: '$t');
        expect(t.out.trim(), matches(RegExp(r'^\d{6}$')));
      }
    });
  });
}
