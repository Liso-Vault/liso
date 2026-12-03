// SPDX-License-Identifier: Apache-2.0
import 'package:liso_packs/liso_packs.dart';
import 'package:test/test.dart';

import '_repo.dart';

void main() {
  late PackRegistry registry;
  setUpAll(() => registry = PackRegistry.loadBundled(firstPartyPacks()));
  final now = DateTime.utc(2026, 12, 1);

  AuditItem login(
    String id, {
    String? password,
    String url = 'https://example.com',
    String? totp,
    DateTime? changed,
  }) => AuditItem(
    id: id,
    templateId: 'liso.login',
    title: id,
    fields: {
      'username': 'alice',
      'password': password ?? 'Kx9!vQ2#mL7@pR4z-$id',
      'website': url,
      'totp': ?totp,
    },
    fieldTypes: registry.template('liso.login')!.fieldTypes,
    urls: [url],
    updatedAt: changed ?? DateTime.utc(2026, 11, 1),
    passwordUpdatedAt: changed ?? DateTime.utc(2026, 11, 1),
  );

  test('core audits find weak, reused, old, missing-2FA and http items', () {
    final items = [
      login('strong'),
      login('weak', password: 'abc123'),
      login('reuse-a', password: 'Same-Password-123!'),
      login('reuse-b', password: 'Same-Password-123!'),
      login('old', changed: DateTime.utc(2024, 1, 1)),
      login('google', url: 'https://accounts.google.com'),
      login(
        'google-2fa',
        url: 'https://mail.google.com',
        totp: 'JBSWY3DPEHPK3PXP',
      ),
      login('http', url: 'http://intranet.example.net'),
    ];
    final findings = registry.runAudits(items, now: now);
    Set<String> hits(String audit) => {
      for (final f in findings)
        if (f.auditId == audit) f.itemId,
    };
    expect(hits('liso.audit.weak-password'), {'weak'});
    expect(hits('liso.audit.reused-password'), {'reuse-a', 'reuse-b'});
    expect(hits('liso.audit.old-password'), {'old'});
    expect(hits('liso.audit.missing-2fa'), {'google'});
    expect(hits('liso.audit.http-url'), {'http'});
  });

  test('developer-kit audits and smart views', () {
    final key = AuditItem(
      id: 'aws',
      templateId: 'liso.dev.aws-access-key',
      title: 'AWS',
      fields: const {'access_key_id': 'AKIDEXAMPLE'},
      fieldTypes: registry.template('liso.dev.aws-access-key')!.fieldTypes,
      updatedAt: DateTime.utc(2026, 6, 1),
    );
    expect(registry.runAudits([key], now: now).map((f) => f.auditId), [
      'liso.dev.audit.cloud-key-age',
    ]);
    final views =
        (registry.blueprints.firstWhere(
                  (b) => b['id'] == 'liso.vault.default',
                )['smartViews']!
                as List)
            .cast<Map<String, Object?>>();
    final twoFactor = views.firstWhere((v) => v['id'] == 'two-factor')['where'];
    final items = [login('a'), login('b', totp: 'JBSWY3DPEHPK3PXP')];
    expect(registry.filter(items, twoFactor, now: now).map((i) => i.id), ['b']);
  });

  test('domain matching honours trust', () {
    final d = registry.domains;
    expect(
      d.match('https://mail.google.com', 'https://accounts.google.com').kind,
      DomainMatchKind.sameSite,
    );
    expect(
      d.match('https://google.com', 'https://www.youtube.com').kind,
      DomainMatchKind.equivalent,
    );
    expect(
      d.match('https://google.com', 'https://google.com.evil.net').kind,
      DomainMatchKind.none,
    );
    expect(
      d.match('https://a.github.io', 'https://b.github.io').kind,
      DomainMatchKind.none,
    );

    final third = PackRegistry()..loadDirectory('$fixturesDir/valid/full');
    final m = third.domains.match('https://example.com', 'https://example.net');
    expect(m.kind, DomainMatchKind.suggestion);
    expect(m.autofill, isFalse);
    expect(
      third.domains
          .match(
            'https://example.com',
            'https://example.net',
            confirmedGroups: {m.groupId!},
          )
          .autofill,
      isTrue,
    );
  });

  test('IP address hosts never share a site', () {
    final d = registry.domains;
    const pairs = [
      ('http://192.168.1.1/', 'http://10.0.1.1/'),
      ('http://192.168.1.1:8080/login', 'http://172.16.1.1/'),
      ('http://127.1/', 'http://10.1/'),
      ('http://0x7f000001/', 'http://0x0a000001/'),
      ('http://[::ffff:192.168.1.1]/', 'http://[::ffff:10.0.1.1]/'),
      ('http://[::ffff:192.168.1.1]:8443/', 'http://[::ffff:10.0.1.1]:8443/'),
      ('http://[2001:db8::1]/', 'http://[2001:db8::2]/'),
      ('https://192.168.1.1/', 'https://evil.1.1/'),
    ];
    for (final (a, b) in pairs) {
      expect(d.match(a, b).kind, DomainMatchKind.none, reason: '$a vs $b');
      expect(d.match(a, b).autofill, isFalse);
    }
    expect(d.match('http://192.168.1.1/', 'http://192.168.1.1:8080/x').kind,
        DomainMatchKind.exactHost);
    expect(DomainMatcher.siteOf('http://192.168.1.1/'), isNull);
    expect(DomainMatcher.siteOf('[::1]:8080'), isNull);
    expect(d.passwordChangeUrl('http://10.0.0.1/'), isNull);
    expect(d.twoFactorMethods('http://10.0.0.1/'), isEmpty);
  });

  test('password change URLs stay on the site', () {
    final d = registry.domains;
    expect(
      d.passwordChangeUrl('https://mail.google.com/x'),
      'https://myaccount.google.com/signinoptions/password',
    );
    expect(
      d.passwordChangeUrl('https://shop.unknown-site.co.uk/'),
      'https://unknown-site.co.uk/.well-known/change-password',
    );
    expect(
      d.twoFactorMethods('https://github.com'),
      containsAll(['totp', 'webauthn']),
    );
  });
}
