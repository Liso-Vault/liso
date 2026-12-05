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
/// 6. **Shared vault key** for epoch `e`: `sealed_vault_keys["e"]` = b64url(`0x03 ‖
///    sealed_pq(1219) ‖ ed25519_sig(64) ‖ mldsa65_sig(3309)`), 4593 bytes / 6124 chars, where
///    `sealed_pq` and both signatures are spec §8.3 with the signer (inviter, vault creator or
///    the admin who rotated the key) as "inviter".
/// 7. **Pairing grant** (SPEC §15.7): `SealPQ(utf8(canonicalJson(PairingGrantPayload)),
///    eph_pub, context_ad)` with `v: 2` and `pairing_id`, sent base64url in `PairingGrant.sealed`.
///    The code proof is `HMAC-SHA256(utf8(code), signingBytes("pairing_code", transcript))`.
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

/// Converts wire [c.KdfParams] to [cr.KdfParams], validating spec bounds (Audit C4b:
/// `alg == 'argon2id'`, `8 <= m_kib <= 1048576`, `1 <= t <= 10`, `p == 1`, salt 16B) and
/// enforcing the client-side DoS cap (Audit C4c: `m_kib <= 262144`, `t <= 6`, reporting
/// `unsupported` when exceeded).
cr.KdfParams kdfFromWire(c.KdfParams p) {
  if (p.alg != 'argon2id') {
    throw cr.LisoCryptoException(cr.LisoErrorCode.unsupported, 'KDF algorithm');
  }
  final Uint8List salt;
  try {
    salt = unb64(p.salt);
  } on cr.LisoCryptoException {
    throw cr.LisoCryptoException(cr.LisoErrorCode.malformed, 'KDF salt');
  }
  if (salt.length != 16) {
    throw cr.LisoCryptoException(
      cr.LisoErrorCode.malformed,
      'KDF salt length',
    );
  }
  final params = cr.KdfParams(
    memKib: p.mKib,
    iterations: p.t,
    parallelism: p.p,
    salt: salt,
  );
  cr.assertClientKdfParams(params);
  return params;
}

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

/// Builds the opaque account bundle from binary slots. [passwordSlot] may be omitted for
/// passwordless accounts (SPEC §15.3: `[RecoverySlot, PasswordSlot?]`).
c.AccountBundle buildBundle({
  required Uint8List recoverySlot,
  Uint8List? passwordSlot,
  required Uint8List wrappedKeyset,
}) => c.AccountBundle(
  slots: [
    recoverySlotToWire(recoverySlot),
    if (passwordSlot != null) passwordSlotToWire(passwordSlot),
  ],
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

const int sharedVaultKeyEntryVersion = 0x03;
const int _sealedPqGrantBytes = 1219; // sealPqOverhead (1162) + grant (57)
const int _ed25519SigBytes = 64;
const int _mldsa65SigBytes = cr.mldsa65SignatureBytes; // 3309
const int sharedVaultKeyEntryBytes =
    1 + _sealedPqGrantBytes + _ed25519SigBytes + _mldsa65SigBytes; // 4593

/// Convention 6 (SPEC §8.3, §15.5): a hybrid-signed, X-Wing-sealed v3 vault key grant
/// (`0x03 ‖ sealed_pq(1219) ‖ ed25519_sig(64) ‖ mldsa65_sig(3309)`, 4593 bytes / 6124 chars).
String sharedVaultKeyEntry({
  required String vaultId,
  required int epoch,
  required Uint8List vaultKey,
  required Uint8List signerIdentityPublicKey,
  required Uint8List signerIdentitySecretKey,
  required Uint8List signerPqIdentityPublicKey,
  required Uint8List signerPqIdentitySecretKey,
  required Uint8List recipientIdentityPublicKey,
  required Uint8List recipientPqSharingPublicKey,
  bool deterministicSig = false,
}) {
  final invite = cr.createVaultInviteV3(
    context: cr.VaultInviteV3Context(
      vaultId: uuidBytes(vaultId),
      keyEpoch: epoch,
      inviterIdentityPublicKey: signerIdentityPublicKey,
      inviterPqIdentityPublicKey: signerPqIdentityPublicKey,
      recipientIdentityPublicKey: recipientIdentityPublicKey,
      recipientPqSharingPublicKey: recipientPqSharingPublicKey,
    ),
    vaultKey: vaultKey,
    inviterIdentitySecretKey: signerIdentitySecretKey,
    inviterPqIdentitySecretKey: signerPqIdentitySecretKey,
    deterministicSig: deterministicSig,
  );
  return b64(
    cr.concatBytes([
      Uint8List.fromList([sharedVaultKeyEntryVersion]),
      invite.sealed,
      invite.signature,
      invite.pqSignature,
    ]),
  );
}

/// Opens a v3 shared/emergency vault key entry (4593 bytes, version `0x03`).
/// Rejects any other length as `malformed` and any wrong version byte as `unsupported`.
/// Throws [LisoSecurityException] when verification or decryption fails.
Uint8List openSharedVaultKeyEntry({
  required String vaultId,
  required int epoch,
  required String entry,
  required Uint8List signerIdentityPublicKey,
  required Uint8List signerPqIdentityPublicKey,
  required Uint8List recipientIdentityPublicKey,
  required Uint8List recipientPqSharingPublicKey,
  required Uint8List recipientPqSharingSecretKey,
}) {
  final Uint8List raw;
  try {
    raw = unb64(entry);
  } on cr.LisoCryptoException {
    throw const LisoSecurityException('malformed shared vault key entry');
  }
  if (raw.length != sharedVaultKeyEntryBytes) {
    throw const LisoSecurityException('malformed shared vault key entry');
  }
  if (raw[0] != sharedVaultKeyEntryVersion) {
    throw const LisoSecurityException(
      'unsupported shared vault key entry version',
    );
  }
  const sealedStart = 1;
  const edSigStart = sealedStart + _sealedPqGrantBytes;
  const pqSigStart = edSigStart + _ed25519SigBytes;
  try {
    return cr.openVaultInviteV3(
      context: cr.VaultInviteV3Context(
        vaultId: uuidBytes(vaultId),
        keyEpoch: epoch,
        inviterIdentityPublicKey: signerIdentityPublicKey,
        inviterPqIdentityPublicKey: signerPqIdentityPublicKey,
        recipientIdentityPublicKey: recipientIdentityPublicKey,
        recipientPqSharingPublicKey: recipientPqSharingPublicKey,
      ),
      sealed: Uint8List.sublistView(raw, sealedStart, edSigStart),
      signature: Uint8List.sublistView(raw, edSigStart, pqSigStart),
      pqSignature: Uint8List.sublistView(raw, pqSigStart),
      recipientPqSharingSecretKey: recipientPqSharingSecretKey,
    );
  } on cr.LisoCryptoException catch (e) {
    throw LisoSecurityException('vault key grant rejected (${e.code.wire})');
  }
}

// ------------------------------------------------------------------ pairing grant

/// SPEC §15.7 step 5: `context_ad = T("liso/v2/pairing-grant", fromHex(pairing_id))`.
Uint8List pairingGrantContextAd(String pairingId) =>
    cr.encodeTuple(['liso/v2/pairing-grant', cr.fromHex(pairingId)]);

/// Convention 7 (SPEC §15.7): what the approver seals to the new device's ephemeral X-Wing key.
/// `account` lets the new device unwrap its keyset with the AMK and sign its own enrollment.
class PairingGrantPayload {
  PairingGrantPayload({
    required this.pairingId,
    required this.accountId,
    required this.amk,
    required this.account,
  });

  factory PairingGrantPayload.decode(
    Uint8List bytes, {
    String? expectedPairingId,
  }) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const LisoSecurityException('pairing grant is not JSON');
    }
    if (json is! Map<String, Object?> ||
        json['v'] != 2 ||
        json['kind'] != 'liso-pairing-grant') {
      throw const LisoSecurityException('unknown pairing grant format');
    }
    final pairingId = json['pairing_id'];
    final accountJson = json['account'];
    final accountId = json['account_id'];
    final amkText = json['amk'];
    if (pairingId is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(pairingId) ||
        accountJson is! Map<String, Object?> ||
        accountId is! String ||
        amkText is! String) {
      throw const LisoSecurityException('malformed pairing grant');
    }
    if (expectedPairingId != null && pairingId != expectedPairingId) {
      throw const LisoSecurityException('pairing grant id mismatch');
    }
    final c.AccountInfo account;
    try {
      // `key_binding_sig` and `pq_key_binding_sig` are optional in the spec vector
      // (`wire.json`) and always populated on live `GET /v1/account`.
      final normalizedAccount = <String, Object?>{
        ...accountJson,
        if (!accountJson.containsKey('key_binding_sig')) 'key_binding_sig': '',
        if (!accountJson.containsKey('pq_key_binding_sig'))
          'pq_key_binding_sig': '',
      };
      account = c.AccountInfo.fromJson(normalizedAccount);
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
      pairingId: pairingId,
      accountId: accountId,
      amk: amk,
      account: account,
    );
  }

  final String pairingId;
  final String accountId;
  final Uint8List amk;
  final c.AccountInfo account;

  Uint8List encode() {
    final accountJson = account.toJson();
    if (account.keyBindingSig.isEmpty) accountJson.remove('key_binding_sig');
    if (account.pqKeyBindingSig.isEmpty) {
      accountJson.remove('pq_key_binding_sig');
    }
    return Uint8List.fromList(
      utf8.encode(
        c.canonicalJson({
          'v': 2,
          'kind': 'liso-pairing-grant',
          'pairing_id': pairingId,
          'account_id': accountId,
          'amk': b64(amk),
          'account': accountJson,
        }),
      ),
    );
  }

  void dispose() => cr.wipe(amk);

  @override
  String toString() => 'PairingGrantPayload(<redacted>)';
}

// ------------------------------------------------------------------ DeviceSeed v2 (SPEC §10.3)

const int deviceSeedVersion = 0x02;
const int deviceSeedV2Length = 65; // 1 + 32 + 32

/// Generates a 65-byte `DeviceSeed v2` (`0x02 ‖ ed25519_seed(32) ‖ mldsa65_seed(32)`).
Uint8List generateDeviceSeedV2() {
  final edSeed = cr.randomBytes(32);
  final pqSeed = cr.randomBytes(cr.mldsa65SeedBytes);
  try {
    return cr.concatBytes([
      Uint8List.fromList([deviceSeedVersion]),
      edSeed,
      pqSeed,
    ]);
  } finally {
    cr.wipe(edSeed);
    cr.wipe(pqSeed);
  }
}

/// Decodes a 65-byte `DeviceSeed v2`. Throws [cr.LisoCryptoException] with `unsupported` when
/// given a legacy 32-byte v1 device seed or an unknown version byte, or `malformed` otherwise.
({Uint8List ed25519Seed, Uint8List mldsa65Seed}) decodeDeviceSeedV2(
  Uint8List bytes,
) {
  if (bytes.length == 32) {
    throw cr.LisoCryptoException(
      cr.LisoErrorCode.unsupported,
      'legacy v1 device seed',
    );
  }
  if (bytes.length != deviceSeedV2Length) {
    throw cr.LisoCryptoException(
      cr.LisoErrorCode.malformed,
      'device seed length',
    );
  }
  if (bytes[0] != deviceSeedVersion) {
    throw cr.LisoCryptoException(
      cr.LisoErrorCode.unsupported,
      'device seed version',
    );
  }
  return (
    ed25519Seed: bytes.sublist(1, 33),
    mldsa65Seed: bytes.sublist(33, 65),
  );
}

// ------------------------------------------------------------------ Account key binding v2 (SPEC §8.4)

/// Cross-signs the v2 account key binding statement with both Ed25519 (`key_binding`) and
/// ML-DSA-65 (`key_binding_pq`).
({String keyBindingSig, String pqKeyBindingSig}) signKeyBinding({
  required String accountId,
  required cr.AccountKeyset keyset,
}) {
  final stmt = c.KeyBindingStatement(
    accountId: accountId,
    identityPubkey: b64(keyset.identityPublicKey),
    pqSharingPubkey: b64(keyset.pqSharingPublicKey),
    pqIdentityPubkey: b64(keyset.pqIdentityPublicKey),
  );
  final json = stmt.toJson();
  final edSig = cr.signDetached(
    c.signingBytes(c.SignaturePurpose.keyBinding, json),
    keyset.identitySecretKey,
  );
  final pqSig = cr.mldsa65Sign(
    c.signingBytes(c.SignaturePurpose.keyBindingPq, json),
    keyset.pqIdentitySecretKey,
    publicKey: keyset.pqIdentityPublicKey,
  );
  return (keyBindingSig: b64(edSig), pqKeyBindingSig: b64(pqSig));
}

/// Verifies BOTH `key_binding_sig` (`key_binding`) and `pq_key_binding_sig` (`key_binding_pq`)
/// for an account's published keys (SPEC §8.4). Never throws.
bool verifyKeyBinding({
  required String accountId,
  required String identityPubkey,
  required String pqSharingPubkey,
  required String pqIdentityPubkey,
  required String keyBindingSig,
  required String pqKeyBindingSig,
}) {
  try {
    final edPk = unb64(identityPubkey);
    final pqShPk = unb64(pqSharingPubkey);
    final pqIdPk = unb64(pqIdentityPubkey);
    final edSig = unb64(keyBindingSig);
    final pqSig = unb64(pqKeyBindingSig);
    if (edPk.length != 32 ||
        pqShPk.length != cr.xwingPublicKeyBytes ||
        pqIdPk.length != cr.mldsa65PublicKeyBytes ||
        edSig.length != 64 ||
        pqSig.length != cr.mldsa65SignatureBytes) {
      return false;
    }
    final stmt = c.KeyBindingStatement(
      accountId: accountId,
      identityPubkey: identityPubkey,
      pqSharingPubkey: pqSharingPubkey,
      pqIdentityPubkey: pqIdentityPubkey,
    );
    final json = stmt.toJson();
    final edOk = cr.verifyDetached(
      edSig,
      c.signingBytes(c.SignaturePurpose.keyBinding, json),
      edPk,
    );
    final pqOk = cr.mldsa65Verify(
      pqSig,
      c.signingBytes(c.SignaturePurpose.keyBindingPq, json),
      pqIdPk,
    );
    return edOk && pqOk;
  } on Object {
    return false;
  }
}

/// Liso ID as sent on the wire (`^[A-Z2-7]{16}$`): spec §9.2 without the dashes.
String wireLisoId(
  Uint8List identityPublicKey,
  Uint8List pqIdentityPublicKey,
) => cr.lisoId(identityPublicKey, pqIdentityPublicKey).replaceAll('-', '');

/// Liso ID for display: `XXXX-XXXX-XXXX-XXXX`.
String displayLisoId(String wire) {
  final s = wire.replaceAll('-', '').toUpperCase();
  final parts = <String>[];
  for (var i = 0; i < s.length; i += 4) {
    parts.add(s.substring(i, i + 4 > s.length ? s.length : i + 4));
  }
  return parts.join('-');
}
