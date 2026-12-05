// SPDX-License-Identifier: Apache-2.0
// Shared wire-encoding vectors (packages/crypto-spec/vectors/wire.json, SPEC §15). The TS SDK
// (packages/liso-sync-ts/test/crosslang.test.ts) runs the same file.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_sdk/src/core/wire_formats.dart';
import 'package:test/test.dart';

import 'support.dart';

Uint8List _h(Object? s) => cr.fromHex(s! as String);

void main() {
  final v = jsonDecode(
    File('$repoRoot/packages/crypto-spec/vectors/wire.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final acc = v['account']! as Map<String, Object?>;
  final accountId = acc['account_id']! as String;
  final scope = cr.uuidToBytes(accountId);
  late cr.AccountKeyset ks;

  setUpAll(() async {
    await cr.ready();
    ks = cr.keysetFromSecrets(
      _h(acc['identity_seed']),
      _h(acc['pq_sharing_seed']),
      _h(acc['pq_identity_seed']),
    );
  });

  test('WrappedKey binary <-> exact contract JSON', () {
    for (final c in (v['wrapped_key']! as List).cast<Map<String, Object?>>()) {
      final wire = wrappedKeyToWire(_h(c['binary']));
      expect(wire.toJson(), c['json']);
      expect(canonicalJson(wire.toJson()), c['canonical']);
      final bin = wrappedKeyFromWire(
        WrappedKey.fromJson(c['json']! as Map<String, Object?>),
      );
      expect(cr.toHex(bin), c['binary']);
      final key = cr.unwrapKey(
        wrappingKey: _h(c['wrapping_key']),
        wrapped: bin,
        slotType: c['slot_type']! as String,
        scopeId: _h(c['scope_id']),
      );
      expect(cr.toHex(key), c['key']);
    }
    for (final c
        in (v['wrapped_key_invalid']! as List).cast<Map<String, Object?>>()) {
      expect(
        () => wrappedKeyFromWire(
          WrappedKey.fromJson(c['json']! as Map<String, Object?>),
        ),
        throwsA(isA<LisoSecurityException>()),
        reason: c['name'] as String?,
      );
    }
  });

  test('password slot, recovery slot and bundle encode exactly', () {
    final ps = v['password_slot']! as Map<String, Object?>;
    final rs = v['recovery_slot']! as Map<String, Object?>;
    final b = v['bundle']! as Map<String, Object?>;
    expect(passwordSlotToWire(_h(ps['binary'])).toJson(), ps['json']);
    expect(canonicalJson(ps['json']), ps['canonical']);
    expect(
      cr.toHex(
        passwordSlotFromWire(
          AccountSlot.fromJson(ps['json']! as Map<String, Object?>),
        ),
      ),
      ps['binary'],
    );
    expect(recoverySlotToWire(_h(rs['binary'])).toJson(), rs['json']);
    final bundle = buildBundle(
      recoverySlot: _h(rs['binary']),
      passwordSlot: _h(ps['binary']),
      wrappedKeyset: wrappedKeyFromWire(
        WrappedKey.fromJson(
          (b['json']! as Map<String, Object?>)['wrapped_keyset']!
              as Map<String, Object?>,
        ),
      ),
    );
    expect(canonicalJson(bundle.toJson()), b['canonical']);
    final parsed = AccountBundle.fromJson(b['json']! as Map<String, Object?>);
    final amk = cr.openPasswordSlot(
      password: acc['password']! as String,
      slot: passwordSlotFromWire(findSlot(parsed, SlotType.password)!),
      accountId: scope,
    );
    expect(cr.toHex(amk), acc['amk']);
    final rec = cr.openRecoverySlot(
      recoveryKek: _h(acc['recovery_kek']),
      slot: recoverySlotFromWire(findSlot(parsed, SlotType.recovery)!),
      accountId: scope,
    );
    expect(cr.toHex(rec), acc['amk']);
    final keys = AccountKeys.open(
      accountId: accountId,
      amk: amk,
      wrappedKeyset: parsed.wrappedKeyset,
      expectedIdentityPubkey: cr.toBase64Url(_h(acc['identity_public_key'])),
      expectedPqIdentityPubkey: cr.toBase64Url(
        _h(acc['pq_identity_public_key']),
      ),
      expectedPqSharingPubkey: cr.toBase64Url(_h(acc['pq_sharing_public_key'])),
    );
    expect(cr.toHex(keys.identityPublicKey), acc['identity_public_key']);
    expect(cr.toHex(keys.pqIdentityPublicKey), acc['pq_identity_public_key']);
    expect(cr.toHex(keys.pqSharingPublicKey), acc['pq_sharing_public_key']);
  });

  test('personal vault key entry', () {
    final p = v['personal_vault_key']! as Map<String, Object?>;
    final vk = openPersonalVaultKeyEntry(
      amk: _h(acc['amk']),
      vaultId: p['vault_id']! as String,
      entry: p['entry']! as String,
    );
    expect(cr.toHex(vk), p['vault_key']);
  });

  test('signed shared vault key entries (v3) and their negative cases', () {
    Uint8List open(Map<String, Object?> c) => openSharedVaultKeyEntry(
      vaultId: c['vault_id']! as String,
      epoch: c['epoch']! as int,
      entry: c['entry']! as String,
      signerIdentityPublicKey: _h(c['signer_identity_public_key']),
      signerPqIdentityPublicKey: _h(c['signer_pq_identity_public_key']),
      recipientIdentityPublicKey: ks.identityPublicKey,
      recipientPqSharingPublicKey: ks.pqSharingPublicKey,
      recipientPqSharingSecretKey: ks.pqSharingSecretKey,
    );
    final cases = (v['shared_vault_key']! as List).cast<Map<String, Object?>>();
    for (final c in cases) {
      expect(cr.toHex(open(c)), c['vault_key'], reason: c['name'] as String?);
    }
    for (final c
        in (v['shared_vault_key_invalid']! as List)
            .cast<Map<String, Object?>>()) {
      expect(
        () => open(c),
        throwsA(isA<LisoSecurityException>()),
        reason: c['name'] as String?,
      );
    }
    // Wrong length -> malformed; wrong version byte -> unsupported.
    expect(
      () => open({...cases.first, 'entry': cr.toBase64Url(Uint8List(169))}),
      throwsA(
        isA<LisoSecurityException>().having(
          (e) => e.message,
          'message',
          contains('malformed'),
        ),
      ),
    );
    final wrongVer = Uint8List.fromList(
      cr.fromBase64Url(cases.first['entry']! as String),
    );
    wrongVer[0] = 0x02;
    expect(
      () => open({...cases.first, 'entry': cr.toBase64Url(wrongVer)}),
      throwsA(
        isA<LisoSecurityException>().having(
          (e) => e.message,
          'message',
          contains('unsupported'),
        ),
      ),
    );
    // What this SDK writes has the same v3 layout (4593 bytes / 6124 chars) and opens with the signer keys.
    final signer = cr.keysetFromSecrets(
      Uint8List(32)..fillRange(0, 32, 9),
      Uint8List(32)..fillRange(0, 32, 8),
      Uint8List(32)..fillRange(0, 32, 7),
    );
    final vaultId = cases.first['vault_id']! as String;
    final e = sharedVaultKeyEntry(
      vaultId: vaultId,
      epoch: 4,
      vaultKey: _h(cases.first['vault_key']),
      signerIdentityPublicKey: signer.identityPublicKey,
      signerIdentitySecretKey: signer.identitySecretKey,
      signerPqIdentityPublicKey: signer.pqIdentityPublicKey,
      signerPqIdentitySecretKey: signer.pqIdentitySecretKey,
      recipientIdentityPublicKey: ks.identityPublicKey,
      recipientPqSharingPublicKey: ks.pqSharingPublicKey,
    );
    expect(e.length, 6124);
    expect(cr.fromBase64Url(e).length, sharedVaultKeyEntryBytes);
    expect(
      cr.toHex(
        open({
          'vault_id': vaultId,
          'epoch': 4,
          'entry': e,
          'signer_identity_public_key': cr.toHex(signer.identityPublicKey),
          'signer_pq_identity_public_key': cr.toHex(signer.pqIdentityPublicKey),
        }),
      ),
      cases.first['vault_key'],
    );
  });

  test('Liso ID wire and display forms', () {
    final l = v['liso_id']! as Map<String, Object?>;
    expect(
      wireLisoId(_h(l['identity_public_key']), _h(l['pq_identity_public_key'])),
      l['wire'],
    );
    expect(displayLisoId(l['wire']! as String), l['display']);
  });

  test('pairing QR v2 text, code MACs and X-Wing grant', () {
    final p = v['pairing']! as Map<String, Object?>;
    final qr = PairingQr.fromJson(p['qr']! as Map<String, Object?>);
    expect(encodePairingQr(qr), p['qr_text']);
    expect(decodePairingQr(p['qr_text']! as String).toJson(), p['qr']);
    final t = PairingCodeTranscript.fromJson(
      p['transcript']! as Map<String, Object?>,
    );
    expect(
      utf8.decode(signingBytes(SignaturePurpose.pairingCode, t.toJson())),
      p['mac_message'],
    );
    for (final c in (p['codes']! as List).cast<Map<String, Object?>>()) {
      expect(cr.toBase64Url(pairingCodeMac(c['code']! as String, t)), c['mac']);
    }
    final offerQr = PairingOfferQr.fromJson(
      p['offer_qr']! as Map<String, Object?>,
    );
    expect(encodePairingOfferQr(offerQr), p['offer_qr_text']);
    expect(
      decodePairingOfferQr(p['offer_qr_text']! as String).toJson(),
      p['offer_qr'],
    );
    expect(
      utf8.decode(signingBytes(SignaturePurpose.pairingJoin, t.toJson())),
      p['join_mac_message'],
    );
    expect(
      cr.toBase64Url(
        pairingJoinMac(cr.fromBase64Url(p['join_key']! as String), t),
      ),
      p['join_mac'],
    );
    final g = p['grant']! as Map<String, Object?>;
    final gj = g['json']! as Map<String, Object?>;
    final pairingId = gj['pairing_id']! as String;
    final vecAccountJson = gj['account']! as Map<String, Object?>;
    final payload = PairingGrantPayload(
      pairingId: pairingId,
      accountId: accountId,
      amk: _h(acc['amk']),
      account: AccountInfo.fromJson({
        ...vecAccountJson,
        if (!vecAccountJson.containsKey('key_binding_sig'))
          'key_binding_sig': '',
        if (!vecAccountJson.containsKey('pq_key_binding_sig'))
          'pq_key_binding_sig': '',
      }),
    );
    expect(utf8.decode(payload.encode()), g['plaintext']);
    final contextAd = pairingGrantContextAd(pairingId);
    expect(cr.toHex(contextAd), g['context_ad']);
    final opened = cr.openSealedBoxPq(
      cr.fromBase64Url(g['sealed']! as String),
      _h(p['eph_public_key']),
      _h(p['eph_secret_key']),
      contextAd: contextAd,
    );
    final d = PairingGrantPayload.decode(opened);
    expect(d.pairingId, pairingId);
    expect(d.accountId, accountId);
    expect(cr.toHex(d.amk), acc['amk']);
    expect(utf8.decode(d.encode()), g['plaintext']);
    final keys = AccountKeys.open(
      accountId: d.accountId,
      amk: d.amk,
      wrappedKeyset: d.account.bundle.wrappedKeyset,
      expectedIdentityPubkey: d.account.identityPubkey,
      expectedPqIdentityPubkey: d.account.pqIdentityPubkey,
      expectedPqSharingPubkey: d.account.pqSharingPubkey,
    );
    expect(cr.toHex(keys.identityPublicKey), acc['identity_public_key']);
    expect(cr.toHex(keys.pqIdentityPublicKey), acc['pq_identity_public_key']);
    for (final c
        in (p['grant_invalid']! as List).cast<Map<String, Object?>>()) {
      expect(
        () => PairingGrantPayload.decode(
          Uint8List.fromList(utf8.encode(c['plaintext']! as String)),
          expectedPairingId: pairingId,
        ),
        throwsA(isA<LisoSecurityException>()),
        reason: c['name'] as String?,
      );
    }
  });
}
