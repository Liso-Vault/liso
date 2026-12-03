// SPDX-License-Identifier: Apache-2.0
// Every first-party pack, the example pack and the agent kit pass --strict; the registry
// loads them and exposes templates, importers, audits, themes and policies.
import 'package:liso_packs/liso_packs.dart';
import 'package:test/test.dart';

import '_repo.dart';

const _v1Categories = [
  'cryptoWallet',
  'login',
  'password',
  'email',
  'otp',
  'note',
  'insurance',
  'healthInsurance',
  'cashCard',
  'bankAccount',
  'identity',
  'passport',
  'medicalRecord',
  'driversLicense',
  'wirelessRouter',
  'softwareLicense',
  'membership',
  'outdoorLicense',
  'rewardsProgram',
  'socialSecurity',
  'apiCredential',
  'database',
  'server',
  'encryption',
  'custom',
];

void main() {
  late PackRegistry registry;
  setUpAll(() => registry = PackRegistry.loadBundled(firstPartyPacks()));

  test('first-party packs pass --strict with cross-pack refs resolved', () {
    expect(registry.packs.map((p) => p.id).toSet(), {
      'dev.liso.core-vault',
      'dev.liso.core-wordlists',
      'dev.liso.core-domains',
      'dev.liso.core-audits',
      'dev.liso.core-importers',
      'dev.liso.developer-kit',
      'dev.liso.family-emergency',
      'dev.liso.themes-collection',
      'dev.liso.web3-kit',
    });
    for (final p in registry.packs) {
      expect(p.result.errors, isEmpty, reason: p.id);
      expect(p.result.warnings, isEmpty, reason: p.id);
    }
  });

  test('examples/hello-pack passes as a third-party pack; agent-kit as a plain plugin', () {
    final hello = PackValidator.checkDirectory(
      '$repoRoot/examples/hello-pack',
      strict: true,
    );
    expect(hello.errors, isEmpty);
    expect(hello.packId, 'com.example.hello');
    final kit = PackValidator.checkDirectory(
      '$repoRoot/agent-kit',
      strict: true,
      trust: PackTrust.firstParty,
    );
    expect(kit.errors, isEmpty, reason: kit.errors.join('\n'));
    expect(kit.packId, isNull);
  });

  test('core-vault has one template per v1 category, faithful to v1', () {
    for (final c in _v1Categories) {
      final t = registry.legacyTemplate(c);
      expect(t, isNotNull, reason: c);
      expect(t!.legacyCategory, c);
      expect(t.fields.every((f) => f.legacyIdentifier != null), isTrue);
    }
    final login = registry.legacyTemplate('login')!;
    expect(login.fields.map((f) => f.type), [
      'textField',
      'password',
      'url',
      'totp',
      'section',
      'textArea',
    ]);
    expect(login.primaryField, 'website');
    final otp = registry.legacyTemplate('otp')!;
    expect(otp.field('interval')!.defaultValue, '30');
    expect(otp.field('algorithm')!.choices.map((c) => c.value), [
      'sha1',
      'sha256',
      'sha512',
    ]);
    expect(
      registry
          .legacyTemplate('socialSecurity')!
          .fieldForLegacyIdentifier('')!
          .key,
      'number',
    );
    final types = {
      for (final t in registry.templates) ...t.fields.map((f) => f.type),
    };
    for (final t in [
      ...kV1FieldTypes.where(
        (t) => ![
          'time',
          'datetime',
          'coordinates',
          'divider',
          'spacer',
        ].contains(t),
      ),
      'passkey',
      'sshKey',
      'file',
    ]) {
      expect(types, contains(t), reason: 'some template uses $t');
    }
  });

  test('modern templates, blueprints, themes and policies', () {
    for (final id in [
      'liso.login',
      'liso.secure-note',
      'liso.card',
      'liso.identity',
      'liso.passkey',
      'liso.ssh-key',
      'liso.api-credential',
      'liso.database',
      'liso.server',
      'liso.wifi',
      'liso.software-license',
      'liso.crypto-wallet',
      'liso.document',
    ]) {
      expect(registry.template(id), isNotNull, reason: id);
    }
    expect(registry.template('liso.passkey')!.schemaOnly, isTrue);
    expect(
      registry.blueprints.map((b) => b['id']),
      containsAll(['liso.vault.default', 'liso.family.emergency-kit']),
    );
    final theme = registry.defaultTheme!;
    expect(theme.id, 'liso.theme.obsidian-mint');
    expect(theme.argb('background'), 0xFF141414);
    expect(theme.argb('primary'), 0xFF02F297);
    final pass = registry.policy('liso.policy.passphrase')!;
    final words = registry.wordlist(
      pass['wordlist']! as String,
      fromPack: 'dev.liso.core-wordlists',
    )!;
    expect(words, hasLength(7776));
    expect(words.first, 'abacus');
    expect(registry.themes.first.colors, isNotEmpty);
    expect(
      registry.packs
          .firstWhere((p) => p.id == 'dev.liso.themes-collection')
          .icons
          .keys,
      ['looks/icons/liso-mark.svg'],
    );
  });

  test('cli plugins resolve env and flags without a shell', () {
    final aws = registry.cliPlugins.firstWhere((c) => c.id == 'liso.cli.aws');
    final r = aws.resolve({
      'access_key_id': 'AKIDEXAMPLE',
      'secret_access_key': 's3cr3t',
    });
    expect(r.env, {
      'AWS_ACCESS_KEY_ID': 'AKIDEXAMPLE',
      'AWS_SECRET_ACCESS_KEY': 's3cr3t',
    });
    expect(r.args, isEmpty);
    expect(() => aws.resolve({'access_key_id': 'x'}), throwsStateError);
    final kubectl = registry.cliPlugins.firstWhere(
      (c) => c.id == 'liso.cli.kubectl',
    );
    expect(
      kubectl.resolve({'server': 'https://k8s.example', 'token': 't'}).args,
      ['--server', 'https://k8s.example', '--token', 't'],
    );
  });

  test('a third-party pack cannot be loaded with reserved ids', () {
    expect(
      () => PackRegistry().loadDirectory(
        '$fixturesDir/invalid/reserved-namespace',
      ),
      throwsA(isA<PackRejectedException>()),
    );
  });
}
