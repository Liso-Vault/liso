// SPDX-License-Identifier: Apache-2.0
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_sdk/src/core/wire_formats.dart' show sharedVaultKeyEntry;
import 'package:test/test.dart';

PinnedIdentity _identity(
  String accountId,
  cr.AccountKeyset ks, {
  bool verified = false,
}) => PinnedIdentity(
  accountId: accountId,
  lisoId: wireLisoId(ks.identityPublicKey, ks.pqIdentityPublicKey),
  identityPubkey: cr.toBase64Url(ks.identityPublicKey),
  pqIdentityPubkey: cr.toBase64Url(ks.pqIdentityPublicKey),
  pqSharingPubkey: cr.toBase64Url(ks.pqSharingPublicKey),
  verified: verified,
);

void main() {
  setUpAll(cr.ready);

  group('IdentityDirectory (TOFU)', () {
    test(
      'pins, upgrades to verified, rejects a changed key and a forged Liso ID',
      () async {
        final store = MemoryLocalStore();
        await store.open();
        final dir = IdentityDirectory(store: store);
        final a = cr.generateAccountKeyset();
        final pinned = await dir.pin(_identity('acc-a', a));
        expect(pinned.verified, isFalse);
        expect(
          (await dir.pin(_identity('acc-a', a, verified: true))).verified,
          isTrue,
        );
        expect(
          (await dir.pin(_identity('acc-a', a))).verified,
          isTrue,
        ); // never downgraded

        final other = cr.generateAccountKeyset();
        await expectLater(
          dir.pin(_identity('acc-a', other)),
          throwsA(isA<LisoSecurityException>()),
        );
        final forged = PinnedIdentity(
          accountId: 'acc-b',
          lisoId: wireLisoId(a.identityPublicKey, a.pqIdentityPublicKey),
          identityPubkey: cr.toBase64Url(other.identityPublicKey),
          pqIdentityPubkey: cr.toBase64Url(other.pqIdentityPublicKey),
          pqSharingPubkey: cr.toBase64Url(other.pqSharingPublicKey),
        );
        await expectLater(
          dir.pin(forged),
          throwsA(isA<LisoSecurityException>()),
        );

        // persisted in meta
        final again = IdentityDirectory(store: store);
        expect((await again.pinned('acc-a'))!.verified, isTrue);
        await expectLater(
          again.resolve('acc-x'),
          throwsA(isA<LisoStateException>()),
        );
      },
    );

    test('Safety Number states: unverified, verified, changed until re-verified (C6d)', () async {
      final store = MemoryLocalStore();
      await store.open();
      final dir = IdentityDirectory(store: store);
      final me = cr.generateAccountKeyset();
      final a = cr.generateAccountKeyset();
      final b = cr.generateAccountKeyset();
      await dir.pin(_identity('acc-a', a));
      expect(await dir.trust('acc-a'), IdentityTrust.unverified);
      expect(await dir.trust('nobody'), isNull);
      await dir.markVerified('acc-a');
      expect(await dir.trust('acc-a'), IdentityTrust.verified);

      // The server presents another key: recorded as changed, old key stays pinned.
      await expectLater(
        dir.pin(_identity('acc-a', b)),
        throwsA(isA<LisoIdentityChangedException>()),
      );
      final p = (await dir.pinned('acc-a'))!;
      expect(p.trust, IdentityTrust.changed);
      expect(p.identityPubkey, cr.toBase64Url(a.identityPublicKey));
      // The Safety Number to compare is the new key's.
      expect(
        await dir.safetyNumber(
          me.identityPublicKey,
          me.pqIdentityPublicKey,
          'acc-a',
        ),
        cr.safetyNumberV2(
          me.identityPublicKey,
          me.pqIdentityPublicKey,
          b.identityPublicKey,
          b.pqIdentityPublicKey,
        ),
      );
      // Survives a restart, and going back to the old key does not hide the change.
      final again = IdentityDirectory(store: store);
      expect(await again.trust('acc-a'), IdentityTrust.changed);
      expect(
        (await again.pin(_identity('acc-a', a))).trust,
        IdentityTrust.changed,
      );

      // Re-verifying accepts the new key.
      await again.markVerified('acc-a');
      final now = (await again.pinned('acc-a'))!;
      expect(now.trust, IdentityTrust.verified);
      expect(now.identityPubkey, cr.toBase64Url(b.identityPublicKey));
    });

    test('the shared-vault opener refuses keys from a changed signer until re-verified', () async {
      final store = MemoryLocalStore();
      await store.open();
      final dir = IdentityDirectory(
        store: store,
      ); // no server: candidates = owner only
      final meKs = cr.generateAccountKeyset();
      final me = AccountKeys(
        accountId: '0190a5b0-0000-7000-8000-00000000000a',
        amk: cr.generateKey(),
        keyset: meKs,
      );
      final old = cr.generateAccountKeyset();
      final rotated = cr.generateAccountKeyset();
      const owner = '0190a5b0-0000-7000-8000-00000000000b';
      const vaultId = '0190a5b0-0000-7000-8000-00000000000c';
      final vault = StoredVault(
        vaultId: vaultId,
        kind: 'shared',
        role: 'editor',
        ownerAccountId: owner,
        currentEpoch: 2,
        sealedKeys: const {},
      );
      String entry(cr.AccountKeyset signer, int epoch) => sharedVaultKeyEntry(
        vaultId: vaultId,
        epoch: epoch,
        vaultKey: cr.generateKey(),
        signerIdentityPublicKey: signer.identityPublicKey,
        signerIdentitySecretKey: signer.identitySecretKey,
        signerPqIdentityPublicKey: signer.pqIdentityPublicKey,
        signerPqIdentitySecretKey: signer.pqIdentitySecretKey,
        recipientIdentityPublicKey: meKs.identityPublicKey,
        recipientPqSharingPublicKey: meKs.pqSharingPublicKey,
      );
      await dir.pin(_identity(owner, old));
      final unverifiedWarnings = <String>[];
      final open = dir.opener(
        me,
        onUnverifiedSigner: (vid, ep, signer) =>
            unverifiedWarnings.add('$vid:$ep:${signer.accountId}'),
      );
      expect(await open(vault, 1, entry(old, 1)), hasLength(32));
      // Audit C6d (D3 default): unverified signer does not block, but fires warning callback.
      expect(unverifiedWarnings, ['$vaultId:1:$owner']);

      await expectLater(
        dir.pin(_identity(owner, rotated)),
        throwsA(isA<LisoIdentityChangedException>()),
      );
      await expectLater(
        open(vault, 2, entry(rotated, 2)),
        throwsA(isA<LisoIdentityChangedException>()),
      );
      // Not even the old key is used while the change is unresolved.
      await expectLater(
        open(vault, 2, entry(old, 2)),
        throwsA(isA<LisoSecurityException>()),
      );

      await dir.markVerified(owner);
      expect(await open(vault, 2, entry(rotated, 2)), hasLength(32));
    });
  });

  group('HibpClient', () {
    test('k-anonymity range query with padding', () async {
      final hash = HibpClient.sha1Hex('password');
      late http.Request seen;
      final client = HibpClient(
        httpClient: MockClient((req) async {
          seen = req;
          return http.Response(
            '0018A45C4D1DEF81644B54AB7F969B88D65:0\r\n'
            '${hash.substring(5)}:3861493\r\n'
            'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF:0\r\n',
            200,
          );
        }),
      );
      expect(await client.pwnedCount('password'), 3861493);
      expect(seen.url.path, '/range/${hash.substring(0, 5)}');
      expect(seen.headers['Add-Padding'], 'true');
      expect(seen.url.toString(), isNot(contains(hash.substring(5))));
      expect(await client.pwnedCount('not in list'), 0);
    });

    test('errors become LisoNetworkException', () async {
      final client = HibpClient(
        httpClient: MockClient((_) async => http.Response('', 503)),
      );
      await expectLater(
        client.pwnedCount('x'),
        throwsA(isA<LisoNetworkException>()),
      );
    });
  });
}
