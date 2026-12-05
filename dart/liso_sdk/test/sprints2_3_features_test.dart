// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  group('SendService (zero-knowledge ephemeral links)', () {
    test(
      'seals and opens payload without password and parses share URL',
      () async {
        await cr.ready();
        final payload = const SendPayload(
          title: 'Wi-Fi Guest',
          text: 's3cr3t-passphrase',
          notes: 'Valid 24h',
          createdAt: 1700000000000,
        );
        final sealed = SendService.sealPayload(payload);
        expect(sealed.ciphertext, isNot(contains('s3cr3t-passphrase')));
        expect(sealed.keyB64Url, isNotEmpty);

        final opened = SendService.openPayload(
          sealed.ciphertext,
          sealed.keyB64Url,
        );
        expect(opened.title, 'Wi-Fi Guest');
        expect(opened.text, 's3cr3t-passphrase');
        expect(opened.notes, 'Valid 24h');

        final parsed = SendService.parseShareUrl(
          'https://sync.example.com/v1/sends/abc12345678#k=${sealed.keyB64Url}',
        );
        expect(parsed.id, 'abc12345678');
        expect(parsed.keyB64Url, sealed.keyB64Url);
      },
    );

    test('seals and opens payload with Argon2id recipient password and rejects wrong password', () async {
      await cr.ready();
      final sealed = SendService.sealPayload(
        const SendPayload(title: 'API Key', text: 'token-xyz', createdAt: 1),
        password: 'shared-verbal-pin',
        memKib: LisoKdfConfig.testing.memKib,
        iterations: LisoKdfConfig.testing.iterations,
      );
      expect(
        () => SendService.openPayload(sealed.ciphertext, sealed.keyB64Url),
        throwsA(isA<LisoSdkException>()),
      );
      expect(
        () => SendService.openPayload(
          sealed.ciphertext,
          sealed.keyB64Url,
          password: 'wrong-pin',
        ),
        throwsA(isA<LisoSdkException>()),
      );
      final opened = SendService.openPayload(
        sealed.ciphertext,
        sealed.keyB64Url,
        password: 'shared-verbal-pin',
      );
      expect(opened.text, 'token-xyz');
    });

    test('fetchShareUrl strips #k= fragment, handles /send/ URLs with POST claim + fetchMeta, and enforces HTTPS', () async {
      await cr.ready();
      final sealed = SendService.sealPayload(
        const SendPayload(
          title: 'Cross Server',
          text: 'hello-world',
          createdAt: 1,
        ),
      );
      Uri? requestedUri;
      String? requestedMethod;
      final mock = MockClient((req) async {
        requestedUri = req.url;
        requestedMethod = req.method;
        if (req.url.path.endsWith('/meta')) {
          return http.Response(
            jsonEncode({
              'id': 'send12345678',
              'has_password': false,
              'views': 0,
              'max_views': 1,
              'expires_at': 9999999999000,
              'created_at': 1,
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({'ciphertext': sealed.ciphertext}),
          200,
        );
      });
      final meta = await SendService.fetchMeta(
        'https://other.sync.test/send/send12345678/#k=${sealed.keyB64Url}',
        client: mock,
      );
      expect(meta.id, 'send12345678');
      expect(meta.views, 0);
      expect(requestedUri?.path, '/v1/sends/send12345678/meta');

      final payload = await SendService.fetchShareUrl(
        'https://other.sync.test/send/send12345678/#k=${sealed.keyB64Url}',
        client: mock,
      );
      expect(payload.text, 'hello-world');
      expect(requestedMethod, 'POST');
      expect(requestedUri?.fragment, isEmpty);
      expect(requestedUri?.path, '/v1/sends/send12345678/claim');

      await expectLater(
        () => SendService.fetchShareUrl(
          'http://other.sync.test/send/send12345678#k=${sealed.keyB64Url}',
          client: mock,
        ),
        throwsA(isA<LisoSdkException>()),
      );
    });
  });

  group('EmailAliasService (SimpleLogin, addy.io, Fastmail)', () {
    test(
      'persists encrypted config and generates aliases for all 3 providers',
      () async {
        final liso = await openLiso();
        addTearDown(liso.close);
        await liso.createAccount(password: 'pw-12345678');

        // SimpleLogin
        final slMock = MockClient((req) async {
          expect(req.headers['Authentication'], 'sl-key');
          expect(req.url.queryParameters['hostname'], 'example.com');
          return http.Response(
            jsonEncode({'email': 'masked.123@simplelogin.com'}),
            201,
          );
        });
        final slSvc = EmailAliasService(liso, httpClient: () => slMock);
        await slSvc.saveConfig(
          const EmailAliasConfig(
            provider: EmailAliasProvider.simpleLogin,
            apiKey: 'sl-key',
          ),
        );
        expect(slSvc.isConfigured, isTrue);
        expect(
          await slSvc.generate(forSite: 'example.com'),
          'masked.123@simplelogin.com',
        );

        // addy.io
        final addyMock = MockClient((req) async {
          expect(req.headers['Authorization'], 'Bearer addy-key');
          return http.Response(
            jsonEncode({
              'data': {'email': 'random@anonaddy.me'},
            }),
            201,
          );
        });
        final addySvc = EmailAliasService(liso, httpClient: () => addyMock);
        expect(
          await addySvc.generate(
            overrideConfig: const EmailAliasConfig(
              provider: EmailAliasProvider.addyIo,
              apiKey: 'addy-key',
            ),
          ),
          'random@anonaddy.me',
        );

        // Fastmail
        final fmMock = MockClient((req) async {
          if (req.url.path.endsWith('/jmap/session')) {
            return http.Response(
              jsonEncode({
                'apiUrl': 'https://api.fastmail.com/jmap/api/',
                'primaryAccounts': {
                  'https://www.fastmail.com/dev/maskedemail': 'u123',
                },
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'methodResponses': [
                [
                  'MaskedEmail/set',
                  {
                    'created': {
                      'liso': {'email': 'sunny.otter1234@fastmail.com'},
                    },
                  },
                  '0',
                ],
              ],
            }),
            200,
          );
        });
        final fmSvc = EmailAliasService(liso, httpClient: () => fmMock);
        expect(
          await fmSvc.generate(
            forSite: 'shop.test',
            overrideConfig: const EmailAliasConfig(
              provider: EmailAliasProvider.fastmail,
              apiKey: 'fm-key',
            ),
          ),
          'sunny.otter1234@fastmail.com',
        );
      },
    );
  });

  group('TravelModeService', () {
    test('hides non-travel-safe vaults when enabled and restores all when disabled', () async {
      final liso = await openLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw-12345678');

      final personal = liso.personalVaultId;
      final travelVault = newUuidV7();
      final vk = cr.generateKey();
      await liso.engine.upsertVault(
        StoredVault(
          vaultId: travelVault,
          kind: VaultKind.personal.wire,
          role: VaultRole.owner.wire,
          ownerAccountId: liso.accountId,
          currentEpoch: 1,
          sealedKeys: {
            '1': personalVaultKeyEntry(
              amk: liso.keys.amk,
              vaultId: travelVault,
              vaultKey: vk,
            ),
          },
          localOnly: true,
        ),
      );

      expect(liso.travelMode.isEnabled, isFalse);
      expect(
        liso.travelMode.visibleVaultIds(),
        containsAll([personal, travelVault]),
      );

      await liso.travelMode.setVaultSafe(travelVault, safe: true);
      await liso.travelMode.enable();
      expect(liso.travelMode.isEnabled, isTrue);
      expect(liso.travelMode.visibleVaultIds(), [travelVault]);

      await liso.travelMode.disable();
      expect(liso.travelMode.isEnabled, isFalse);
      expect(
        liso.travelMode.visibleVaultIds(),
        containsAll([personal, travelVault]),
      );
    });
  });

  group('ExchangeService (FIDO CXF v1 & KeePass 2.x XML)', () {
    test(
      'CXF v1 export -> import round-trips login, TOTP, SSH key, and folders',
      () async {
        final src = await openLiso();
        addTearDown(src.close);
        await src.createAccount(password: 'pw-12345678');
        final workFolder = await src.folders.create(
          src.personalVaultId,
          'Work',
        );
        await src.items.create(
          vaultId: src.personalVaultId,
          templateId: 'liso.login',
          title: 'GitHub',
          folderId: workFolder.id,
          tags: ['dev'],
          favorite: true,
          urls: [
            const ItemUrl(url: 'https://github.com', match: UrlMatch.domain),
          ],
          values: {
            'username': 'octocat',
            'password': 'gh-password-123',
            'totp': const TotpValue(
              secret: 'JBSWY3DPEHPK3PXP',
              algorithm: OtpAlgorithm.sha1,
              digits: 6,
              period: 30,
            ).toJson(),
          },
          notes: 'Work account',
        );
        final ssh = SshKeys.generateEd25519(comment: 'prod');
        await src.items.create(
          vaultId: src.personalVaultId,
          templateId: 'liso.ssh-key',
          title: 'Prod SSH',
          values: {'private_key': ssh.toJson()},
        );

        final cxfJson = jsonEncode(src.exchange.exportCxf());

        final dst = await openLiso();
        addTearDown(dst.close);
        await dst.createAccount(password: 'pw-12345678');
        final res = await dst.exchange.importCxf(cxfJson);

        expect(res.imported, 2);
        expect(res.foldersCreated, 1);
        final items = dst.items.list(vaultId: dst.personalVaultId);
        expect(items, hasLength(2));
        final gh = items.firstWhere((i) => i.item.title == 'GitHub').item;
        expect(gh.favorite, isTrue);
        expect(gh.tags, ['dev']);
        expect(gh.notes, 'Work account');
        expect(
          fieldValue(gh.fields.firstWhere((f) => f.id == 'username')),
          'octocat',
        );
        expect(
          fieldValue(gh.fields.firstWhere((f) => f.id == 'password')),
          'gh-password-123',
        );
        final sshItem = items
            .firstWhere((i) => i.item.title == 'Prod SSH')
            .item;
        final sshField = sshItem.fields.firstWhere(
          (f) => f.type == 'sshKey',
        ) as ItemFieldSshKey;
        expect(sshField.value?.fingerprint, ssh.fingerprint);
      },
    );

    test('CXF v1 round-trips secure notes and passkeys without dropping private keys', () async {
      final src = await openLiso();
      addTearDown(src.close);
      await src.createAccount(password: 'pw-12345678');
      await src.items.create(
        vaultId: src.personalVaultId,
        templateId: 'liso.secure-note',
        title: 'Recovery Note',
        values: {'note': 'Stored inside note field'},
      );
      final pk = const PasskeyValue(
        credentialId: 'Y3JlZC0x',
        rpId: 'example.com',
        rpName: 'Example',
        userHandle: 'dXNlci0x',
        userName: 'ada@example.com',
        userDisplayName: 'Ada',
        privateKey: 'MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg',
        algorithm: -7,
        discoverable: true,
        signCount: 0,
        createdAt: 1700000000000,
      );
      await src.items.create(
        vaultId: src.personalVaultId,
        templateId: 'liso.passkey',
        title: 'Example Passkey',
        values: {
          'rp_id': pk.rpId,
          'username': pk.userName,
          'user_handle': pk.userHandle,
          'credential_id': pk.credentialId,
          'passkey': pk.toJson(),
        },
      );

      final cxfJson = jsonEncode(src.exchange.exportCxf());
      final dst = await openLiso();
      addTearDown(dst.close);
      await dst.createAccount(password: 'pw-12345678');

      final preview = dst.exchange.previewCxf(cxfJson);
      expect(preview.itemCount, 2);
      expect(preview.passkeyCount, 1);

      final res = await dst.exchange.importCxf(cxfJson);
      expect(res.imported, 2);
      final imported = dst.items.list(vaultId: dst.personalVaultId);
      final noteItem = imported
          .firstWhere((i) => i.item.title == 'Recovery Note')
          .item;
      expect(noteItem.template.templateId, 'liso.secure-note');
      expect(
        fieldValue(noteItem.fields.firstWhere((f) => f.id == 'note')),
        'Stored inside note field',
      );

      final pkItem = imported
          .firstWhere((i) => i.item.title == 'Example Passkey')
          .item;
      final pkField = pkItem.fields.whereType<ItemFieldPasskey>().single;
      expect(pkField.value?.credentialId, 'Y3JlZC0x');
      expect(pkField.value?.privateKey, pk.privateKey);
    });

    test('importKeePassXml handles self-closing <Value /> and numeric XML entities', () async {
      final liso = await openLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw-12345678');

      const xml = '''
<?xml version="1.0" encoding="utf-8"?>
<KeePassFile>
  <Root>
    <Group>
      <Name>Root</Name>
      <Group />
      <Group>
        <Name>Dev</Name>
        <Entry>
          <String><Key>Title</Key><Value>O&#39;Reilly &#x26; Co</Value></String>
          <String><Key>UserName</Key><Value /></String>
          <String><Key>Password</Key><Value Protected="True">P&#x21;ss</Value></String>
          <String><Key>Notes</Key><Value Protected="True" /></String>
          <String><Key>URL</Key><Value>https://oreilly.example.com</Value></String>
        </Entry>
      </Group>
    </Group>
  </Root>
</KeePassFile>
''';
      final preview = liso.exchange.previewKeePassXml(xml);
      expect(preview.itemCount, 1);
      expect(preview.folderCount, 1);

      final res = await liso.exchange.importKeePassXml(xml);
      expect(res.imported, 1);
      final item = liso.items.list(vaultId: liso.personalVaultId).single.item;
      expect(item.title, "O'Reilly & Co");
      expect(
        fieldValue(item.fields.firstWhere((f) => f.id == 'password')),
        'P!ss',
      );
      expect(
        fieldValue(item.fields.firstWhere((f) => f.id == 'website')),
        'https://oreilly.example.com',
      );
    });

    test(
      'importKeePassXml imports nested groups, TOTP, tags, and ignores History',
      () async {
        final liso = await openLiso();
        addTearDown(liso.close);
        await liso.createAccount(password: 'pw-12345678');

        const xml = '''
<?xml version="1.0" encoding="utf-8"?>
<KeePassFile>
  <Root>
    <Group>
      <Name>Root</Name>
      <Group>
        <Name>Finance</Name>
        <Entry>
          <Tags>bank;important</Tags>
          <String><Key>Title</Key><Value>Acme Bank &amp; Trust</Value></String>
          <String><Key>UserName</Key><Value>alice</Value></String>
          <String><Key>Password</Key><Value>Super&lt;Secret&gt;1</Value></String>
          <String><Key>URL</Key><Value>https://bank.example.com</Value></String>
          <String><Key>otp</Key><Value>otpauth://totp/Bank:alice?secret=JBSWY3DPEHPK3PXP</Value></String>
          <String><Key>Notes</Key><Value>Checking account</Value></String>
          <History>
            <Entry>
              <String><Key>Title</Key><Value>OLD HISTORY ENTRY</Value></String>
            </Entry>
          </History>
        </Entry>
      </Group>
    </Group>
  </Root>
</KeePassFile>
''';
        final res = await liso.exchange.importKeePassXml(xml);
        expect(res.imported, 1);
        expect(res.foldersCreated, 1);
        final item = liso.items.list(vaultId: liso.personalVaultId).single.item;
        expect(item.title, 'Acme Bank & Trust');
        expect(item.tags, ['bank', 'important']);
        expect(
          fieldValue(item.fields.firstWhere((f) => f.id == 'password')),
          'Super<Secret>1',
        );
        final totpField =
            item.fields.firstWhere((f) => f.type == 'totp') as ItemFieldTotp;
        expect(totpField.value?.secret, 'JBSWY3DPEHPK3PXP');
      },
    );

    test('importKeePassXml reads KeePass TimeOtp and legacy TOTP fields, keeps custom fields, '
        'nests folders and skips the Recycle Bin', () async {
      final liso = await openLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw-12345678');

      const xml = '''
<?xml version="1.0" encoding="utf-8"?>
<KeePassFile>
  <Meta>
    <RecycleBinEnabled>True</RecycleBinEnabled>
    <RecycleBinUUID>cmVjeWNsZWJpbi11dWlkMQ==</RecycleBinUUID>
  </Meta>
  <Root>
    <Group>
      <UUID>cm9vdC1ncm91cC11dWlkMQ==</UUID>
      <Name>My Database</Name>
      <Group>
        <UUID>d29yay1ncm91cC11dWlkMQ==</UUID>
        <Name>Work</Name>
        <Group>
          <UUID>ZW1haWwtZ3JvdXAtdXVpZA==</UUID>
          <Name>Email</Name>
          <Entry>
            <UUID>ZW50cnktMS11dWlkLTAwMQ==</UUID>
            <String><Key>Title</Key><Value>Work mail</Value></String>
            <String><Key>UserName</Key><Value>bob</Value></String>
            <String><Key>Password</Key><Value Protected="True">pw1</Value></String>
            <String><Key>TimeOtp-Secret-Base32</Key><Value Protected="True">JBSWY3DPEHPK3PXP</Value></String>
            <String><Key>TimeOtp-Length</Key><Value>8</Value></String>
            <String><Key>TimeOtp-Period</Key><Value>60</Value></String>
            <String><Key>TimeOtp-Algorithm</Key><Value>HMAC-SHA-256</Value></String>
            <String><Key>Employee ID</Key><Value>E-42</Value></String>
            <String><Key>PIN</Key><Value Protected="True">1234</Value></String>
          </Entry>
        </Group>
        <Entry>
          <String><Key>Title</Key><Value>VPN</Value></String>
          <String><Key>Password</Key><Value>pw2</Value></String>
          <String><Key>TimeOtp-Secret-Hex</Key><Value>48656c6c6f21deadbeef</Value></String>
        </Entry>
      </Group>
      <Group>
        <UUID>cGVyc29uYWwtZ3JvdXAtdQ==</UUID>
        <Name>Personal</Name>
        <Group>
          <UUID>ZW1haWwyLWdyb3VwLXV1aQ==</UUID>
          <Name>Email</Name>
          <Entry>
            <String><Key>Title</Key><Value>Home mail</Value></String>
            <String><Key>Password</Key><Value>pw3</Value></String>
            <String><Key>TOTP Seed</Key><Value>GEZDGNBVGY3TQOJQ</Value></String>
            <String><Key>TOTP Settings</Key><Value>30;6</Value></String>
          </Entry>
        </Group>
      </Group>
      <Group>
        <UUID>cmVjeWNsZWJpbi11dWlkMQ==</UUID>
        <Name>Recycle Bin</Name>
        <Entry>
          <String><Key>Title</Key><Value>Deleted thing</Value></String>
          <String><Key>Password</Key><Value>gone</Value></String>
        </Entry>
      </Group>
    </Group>
  </Root>
</KeePassFile>
''';
      final preview = liso.exchange.previewKeePassXml(xml);
      expect(preview.itemCount, 3);
      expect(
        preview.folderCount,
        4,
      ); // Work, Work/Email, Personal, Personal/Email

      final res = await liso.exchange.importKeePassXml(xml);
      expect(res.imported, 3);
      expect(res.foldersCreated, 4);

      final items = {
        for (final r in liso.items.list(vaultId: liso.personalVaultId))
          r.item.title: r.item,
      };
      expect(items.keys, isNot(contains('Deleted thing')));

      final folders = {
        for (final f in liso.folders.list(liso.personalVaultId)) f.id: f,
      };
      String pathOf(String? id) {
        final parts = <String>[];
        var cur = id == null ? null : folders[id];
        while (cur != null) {
          parts.insert(0, cur.nameValue);
          cur = cur.parentId == null ? null : folders[cur.parentId];
        }
        return parts.join('/');
      }

      final work = items['Work mail']!;
      expect(pathOf(work.folderId), 'Work/Email');
      final totp = work.fields.whereType<ItemFieldTotp>().single.value!;
      expect(totp.secret, 'JBSWY3DPEHPK3PXP');
      expect(totp.digits, 8);
      expect(totp.period, 60);
      expect(totp.algorithm, OtpAlgorithm.sha256);
      final byLabel = {for (final f in work.fields) f.label: f};
      expect(fieldValue(byLabel['Employee ID']!), 'E-42');
      expect(byLabel['Employee ID']!.sensitive, isFalse);
      expect(fieldValue(byLabel['PIN']!), '1234');
      expect(byLabel['PIN']!.sensitive, isTrue);
      expect(
        byLabel.keys.where((l) => l?.startsWith('TimeOtp') ?? false),
        isEmpty,
      );

      final vpn = items['VPN']!;
      expect(pathOf(vpn.folderId), 'Work');
      expect(
        vpn.fields.whereType<ItemFieldTotp>().single.value!.secret,
        base32Encode([
          0x48,
          0x65,
          0x6c,
          0x6c,
          0x6f,
          0x21,
          0xde,
          0xad,
          0xbe,
          0xef,
        ]),
      );

      final home = items['Home mail']!;
      expect(pathOf(home.folderId), 'Personal/Email');
      expect(
        home.fields.whereType<ItemFieldTotp>().single.value!.secret,
        'GEZDGNBVGY3TQOJQ',
      );
      expect(home.fields.where((f) => f.label == 'TOTP Seed'), isEmpty);
    });
  });

  group('SigningService (hybrid Ed25519+ML-DSA-65 armored signatures v2)', () {
    test(
      'signs and verifies text, rejects tampered message and legacy v1',
      () async {
        final liso = await openLiso();
        addTearDown(liso.close);
        await liso.createAccount(password: 'pw-12345678');

        final armored = liso.signing.signText('Release v2.1.0 approved');
        final verified = SigningService.verifyText(
          armored,
          expectedPublicKey: liso.signing.publicKeyB64Url,
          expectedPqPublicKey: liso.signing.pqPublicKeyB64Url,
        );
        expect(verified.message, 'Release v2.1.0 approved');
        expect(verified.signer, liso.lisoId);
        expect(verified.alg, 'ed25519+ml-dsa-65');
        expect(verified.quantumSafe, isTrue);

        final tampered = armored.replaceFirst('v2.1.0', 'v2.1.1');
        expect(
          () => SigningService.verifyText(tampered),
          throwsA(isA<LisoSdkException>()),
        );

        // CRLF line endings & message quoting a signature marker verify cleanly
        final tricky = liso.signing.signText(
          'Line 1\n-----BEGIN LISO SIGNATURE-----\nLine 2',
        );
        final crlf = tricky.replaceAll('\n', '\r\n');
        final verifiedCrlf = SigningService.verifyText(crlf);
        expect(
          verifiedCrlf.message,
          'Line 1\n-----BEGIN LISO SIGNATURE-----\nLine 2',
        );

        // v2 domain-separates via T("liso/v3/armored-sig", ...), so arbitrary UTF-8 works.
        final withPrefix = liso.signing.signText('liso/v2/sig/example');
        expect(
          SigningService.verifyText(withPrefix).message,
          'liso/v2/sig/example',
        );

        // Legacy v1 blocks are rejected as unsupported.
        const legacyV1 =
            '-----BEGIN LISO SIGNED MESSAGE-----\nhello\n'
            '-----BEGIN LISO SIGNATURE-----\n'
            '{"v":1,"alg":"ed25519","signer":"AAAA","pubkey":"AAAA","sig":"AAAA"}\n'
            '-----END LISO SIGNATURE-----\n';
        expect(
          () => SigningService.verifyText(legacyV1),
          throwsA(isA<LisoUnsupportedException>()),
        );
      },
    );
  });
}
