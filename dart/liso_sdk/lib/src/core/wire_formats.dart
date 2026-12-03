// SPDX-License-Identifier: Apache-2.0
/// How the binary constructions of `packages/crypto-spec/SPEC.md` travel inside the JSON wire
/// contracts of `packages/contracts`. Normative text: SPEC §15 "Wire encodings"; vectors:
/// `packages/crypto-spec/vectors/wire.json` (the TS SDK `@liso/sync-ts` passes the same ones).
/// None of them adds a new primitive.
///
/// 1. **WrappedKey** (spec §4.1 `header ‖ nonce ‖ ct`) ↔ contracts `WrappedKey`
///    `{v, alg: "xchacha20poly1305-ietf", kid, nonce: b64url(24), ct: b64url(ct ‖ tag)}`.
/// 2. **Password slot** (spec §4.3) ↔ `AccountSlot{type: "password", wrapped_amk, kdf}` with
///    `kdf = {alg: "argon2id", m_kib, t, p, salt: b64url(16)}`.
/// 3. **Recovery slot** (spec §4.4) ↔ `AccountSlot{type: "recovery", wrapped_amk}`.
/// 4. **Keyset** (spec §5, slot `keyset`) ↔ `AccountBundle.wrapped_keyset`.
/// 5. **Personal vault key** for epoch `e`: `sealed_vault_keys["e"]` = b64url of the binary
///    WrappedKey (slot `vault-key`, kid `amk`, scope `vault_id`) under the AMK.
/// 6. **Shared vault key** for epoch `e`: `sealed_vault_keys["e"]` = b64url(`sealed(105) ‖
///    signature(64)`), where `sealed` and `signature` are exactly spec §8.2/§8.3 with the signer
///    (inviter, vault creator or the admin who rotated the key) as "inviter". The recipient
///    verifies the signature with the signer's pinned identity key before using the key.
/// 7. **Pairing grant** (PLAN §5.3 step 3): `Seal(utf8(canonicalJson(PairingGrantPayload)),
///    eph_pub)`, sent base64url in `PairingGrant.sealed`. The code proof is
///    `HMAC-SHA256(utf8(code), signingBytes("pairing_code", transcript))`.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart' as c;
import 'package:liso_crypto/liso_crypto.dart' as cr;

import 'errors.dart';
import 'ids.dart';

const String wrapAlgName = 'xchacha20poly1305-ietf';

/// Binary WrappedKey → wire JSON.
c.WrappedKey wrappedKeyToWire(Uint8List wrapped) {
  final h = cr.parseWrappedKeyHeader(wrapped);
  if (wrapped.length < h.length + 24 + 17) {
    throw const LisoSecurityException('wrapped key too short');
  }
  return c.WrappedKey(
    v: h.v,
    alg: wrapAlgName,
    kid: h.kid,
    nonce: b64(Uint8List.sublistView(wrapped, h.length, h.length + 24)),
    ct: b64(Uint8List.sublistView(wrapped, h.length + 24)),
  );
}

/// Wire JSON → binary WrappedKey (the AEAD then authenticates the whole header).
Uint8List wrappedKeyFromWire(c.WrappedKey w) {
  if (w.alg != wrapAlgName) {
    throw LisoSecurityException('unsupported wrap algorithm ${w.alg}');
  }
  if (w.v != cr.wrapVersion) {
    throw LisoSecurityException('unsupported wrapped key version ${w.v}');
  }
  final kid = utf8.encode(w.kid);
  if (kid.isEmpty || kid.length > 64) {
    throw const LisoSecurityException('malformed wrapped key header');
  }
  final Uint8List nonce;
  final Uint8List ct;
  try {
    nonce = unb64(w.nonce);
    ct = unb64(w.ct);
  } on cr.LisoCryptoException {
    throw const LisoSecurityException('malformed wrapped key encoding');
  }
  if (nonce.length != 24) {
    throw const LisoSecurityException('malformed wrapped key nonce');
  }
  return cr.concatBytes([
    Uint8List.fromList([w.v, cr.wrapAlgXChaCha20Poly1305, kid.length]),
    Uint8List.fromList(kid),
    nonce,
    ct,
  ]);
}

c.KdfParams kdfToWire(cr.KdfParams p) => c.KdfParams(
  mKib: p.memKib,
  t: p.iterations,
  p: p.parallelism,
  salt: b64(p.salt),
);

cr.KdfParams kdfFromWire(c.KdfParams p) => cr.KdfParams(
  memKib: p.mKib,
  iterations: p.t,
  parallelism: p.p,
  salt: unb64(p.salt),
);

/// Binary password slot (spec §4.3) → wire slot.
c.AccountSlot passwordSlotToWire(Uint8List slot) {
  final parsed = cr.parsePasswordSlot(slot);
  return c.AccountSlot(
    type: c.SlotType.password,
    wrappedAmk: wrappedKeyToWire(parsed.wrapped),
    kdf: kdfToWire(parsed.params),
  );
}

/// Wire slot → binary password slot.
Uint8List passwordSlotFromWire(c.AccountSlot s) {
  final kdf = s.kdf;
  if (s.type != c.SlotType.password || kdf == null) {
    throw const LisoSecurityException('not a password slot');
  }
  return cr.concatBytes([
    Uint8List.fromList([cr.passwordSlotVersion]),
    cr.encodeKdfParams(kdfFromWire(kdf)),
    wrappedKeyFromWire(s.wrappedAmk),
  ]);
}

c.AccountSlot recoverySlotToWire(Uint8List slot) => c.AccountSlot(
  type: c.SlotType.recovery,
  wrappedAmk: wrappedKeyToWire(slot),
);

Uint8List recoverySlotFromWire(c.AccountSlot s) {
  if (s.type != c.SlotType.recovery) {
    throw const LisoSecurityException('not a recovery slot');
  }
  return wrappedKeyFromWire(s.wrappedAmk);
}

/// Builds the opaque account bundle from binary slots.
c.AccountBundle buildBundle({
  required Uint8List recoverySlot,
  required Uint8List passwordSlot,
  required Uint8List wrappedKeyset,
}) => c.AccountBundle(
  slots: [recoverySlotToWire(recoverySlot), passwordSlotToWire(passwordSlot)],
  wrappedKeyset: wrappedKeyToWire(wrappedKeyset),
);

c.AccountSlot? findSlot(c.AccountBundle b, c.SlotType type) =>
    b.slots.where((s) => s.type == type).firstOrNull;

// ------------------------------------------------------------------ vault key entries

/// Convention 5: AMK-wrapped personal vault key.
String personalVaultKeyEntry({
  required Uint8List amk,
  required String vaultId,
  required Uint8List vaultKey,
}) => b64(
  cr.wrapKey(
    wrappingKey: amk,
    key: vaultKey,
    kid: 'amk',
    slotType: cr.slotVaultKey,
    scopeId: uuidBytes(vaultId),
  ),
);

Uint8List openPersonalVaultKeyEntry({
  required Uint8List amk,
  required String vaultId,
  required String entry,
}) => cr.unwrapKey(
  wrappingKey: amk,
  wrapped: unb64(entry),
  slotType: cr.slotVaultKey,
  scopeId: uuidBytes(vaultId),
);

const int _sealedGrantBytes = 105;
const int _signatureBytes = 64;

/// Convention 6: a signed, sealed vault key grant for one recipient and epoch.
String sharedVaultKeyEntry({
  required String vaultId,
  required int epoch,
  required Uint8List vaultKey,
  required Uint8List signerIdentityPublicKey,
  required Uint8List signerIdentitySecretKey,
  required Uint8List recipientIdentityPublicKey,
  required Uint8List recipientSharingPublicKey,
}) {
  final invite = cr.createVaultInvite(
    context: cr.VaultInviteContext(
      vaultId: uuidBytes(vaultId),
      keyEpoch: epoch,
      inviterIdentityPublicKey: signerIdentityPublicKey,
      recipientIdentityPublicKey: recipientIdentityPublicKey,
      recipientSharingPublicKey: recipientSharingPublicKey,
    ),
    vaultKey: vaultKey,
    inviterIdentitySecretKey: signerIdentitySecretKey,
  );
  return b64(cr.concatBytes([invite.sealed, invite.signature]));
}

/// Opens a convention-6 entry; throws [LisoSecurityException] when the signature does not verify
/// with [signerIdentityPublicKey] or the grant does not match.
Uint8List openSharedVaultKeyEntry({
  required String vaultId,
  required int epoch,
  required String entry,
  required Uint8List signerIdentityPublicKey,
  required Uint8List recipientIdentityPublicKey,
  required Uint8List recipientSharingPublicKey,
  required Uint8List recipientSharingSecretKey,
}) {
  final raw = unb64(entry);
  if (raw.length != _sealedGrantBytes + _signatureBytes) {
    throw const LisoSecurityException('malformed shared vault key entry');
  }
  try {
    return cr.openVaultInvite(
      context: cr.VaultInviteContext(
        vaultId: uuidBytes(vaultId),
        keyEpoch: epoch,
        inviterIdentityPublicKey: signerIdentityPublicKey,
        recipientIdentityPublicKey: recipientIdentityPublicKey,
        recipientSharingPublicKey: recipientSharingPublicKey,
      ),
      sealed: Uint8List.sublistView(raw, 0, _sealedGrantBytes),
      signature: Uint8List.sublistView(raw, _sealedGrantBytes),
      recipientSharingSecretKey: recipientSharingSecretKey,
    );
  } on cr.LisoCryptoException catch (e) {
    throw LisoSecurityException('vault key grant rejected (${e.code.wire})');
  }
}

// ------------------------------------------------------------------ pairing grant

/// Convention 7: what the approver seals to the new device's ephemeral key. `account` lets the
/// new device unwrap its keyset with the AMK and sign its own enrollment (the "enrollment grant").
class PairingGrantPayload {
  PairingGrantPayload({
    required this.accountId,
    required this.amk,
    required this.account,
  });

  factory PairingGrantPayload.decode(Uint8List bytes) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const LisoSecurityException('pairing grant is not JSON');
    }
    if (json is! Map<String, Object?> ||
        json['v'] != 1 ||
        json['kind'] != 'liso-pairing-grant') {
      throw const LisoSecurityException('unknown pairing grant format');
    }
    final accountJson = json['account'];
    final accountId = json['account_id'];
    final amkText = json['amk'];
    if (accountJson is! Map<String, Object?> ||
        accountId is! String ||
        amkText is! String) {
      throw const LisoSecurityException('malformed pairing grant');
    }
    final c.AccountInfo account;
    try {
      account = c.AccountInfo.fromJson(accountJson);
    } on Object {
      throw const LisoSecurityException('malformed pairing grant account');
    }
    if (account.accountId != accountId) {
      throw const LisoSecurityException('pairing grant account mismatch');
    }
    final Uint8List amk;
    try {
      amk = unb64(amkText);
    } on cr.LisoCryptoException {
      throw const LisoSecurityException('malformed pairing grant AMK');
    }
    if (amk.length != 32) {
      throw const LisoSecurityException('pairing grant AMK length');
    }
    return PairingGrantPayload(
      accountId: accountId,
      amk: amk,
      account: account,
    );
  }

  final String accountId;
  final Uint8List amk;
  final c.AccountInfo account;

  Uint8List encode() => Uint8List.fromList(
    utf8.encode(
      c.canonicalJson({
        'v': 1,
        'kind': 'liso-pairing-grant',
        'account_id': accountId,
        'amk': b64(amk),
        'account': account.toJson(),
      }),
    ),
  );

  void dispose() => cr.wipe(amk);

  @override
  String toString() => 'PairingGrantPayload(<redacted>)';
}

/// Liso ID as sent on the wire (`^[A-Z2-7]{8,64}$`): spec §9.2 without the dashes.
String wireLisoId(Uint8List identityPublicKey) =>
    cr.lisoId(identityPublicKey).replaceAll('-', '');

/// Liso ID for display: `XXXX-XXXX-XXXX-XXXX`.
String displayLisoId(String wire) {
  final s = wire.replaceAll('-', '').toUpperCase();
  final parts = <String>[];
  for (var i = 0; i < s.length; i += 4) {
    parts.add(s.substring(i, i + 4 > s.length ? s.length : i + 4));
  }
  return parts.join('-');
}
