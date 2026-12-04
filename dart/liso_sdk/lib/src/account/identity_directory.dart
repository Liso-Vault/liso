// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../core/ids.dart';
import '../core/wire_formats.dart';
import '../store/local_store.dart';
import '../transport/api_client.dart';
import '../vault/keyring.dart';

/// How far this device trusts another account's pinned identity key (Safety Numbers, C6d).
enum IdentityTrust {
  /// Pinned on first use from the server; the user has not compared the Safety Number.
  unverified,

  /// The user compared the Safety Number, or typed the Liso ID (a hash of the key).
  verified,

  /// The server later presented a different key for the account. The old key stays pinned;
  /// keys signed by this account are refused until the user verifies the new Safety Number.
  changed,
}

/// Another account's post-quantum hybrid public keys as this device pinned them.
class PinnedIdentity {
  const PinnedIdentity({
    required this.accountId,
    required this.lisoId,
    required this.identityPubkey,
    required this.pqIdentityPubkey,
    required this.pqSharingPubkey,
    this.verified = false,
    this.changedLisoId,
    this.changedIdentityPubkey,
    this.changedPqIdentityPubkey,
    this.changedPqSharingPubkey,
  });

  factory PinnedIdentity.fromJson(Map<String, Object?> j) => PinnedIdentity(
    accountId: j['account_id']! as String,
    lisoId: j['liso_id']! as String,
    identityPubkey: j['identity_pubkey']! as String,
    pqIdentityPubkey: j['pq_identity_pubkey']! as String,
    pqSharingPubkey: j['pq_sharing_pubkey']! as String,
    verified: j['verified'] == true,
    changedLisoId: j['changed_liso_id'] as String?,
    changedIdentityPubkey: j['changed_identity_pubkey'] as String?,
    changedPqIdentityPubkey: j['changed_pq_identity_pubkey'] as String?,
    changedPqSharingPubkey: j['changed_pq_sharing_pubkey'] as String?,
  );

  final String accountId;

  /// Wire form (no dashes); [displayLisoId] formats it.
  final String lisoId;
  final String identityPubkey;
  final String pqIdentityPubkey;
  final String pqSharingPubkey;

  /// True when the user compared the Safety Number v2 or typed the Liso ID (which is a hash of
  /// both identity keys, so a match proves the keys).
  final bool verified;

  /// The different keys the server presented later (see [IdentityTrust.changed]).
  final String? changedLisoId;
  final String? changedIdentityPubkey;
  final String? changedPqIdentityPubkey;
  final String? changedPqSharingPubkey;

  IdentityTrust get trust => changedIdentityPubkey != null
      ? IdentityTrust.changed
      : verified
      ? IdentityTrust.verified
      : IdentityTrust.unverified;

  Uint8List get identityKey => unb64(identityPubkey);
  Uint8List get pqIdentityKey => unb64(pqIdentityPubkey);
  Uint8List get pqSharingKey => unb64(pqSharingPubkey);

  /// The Ed25519 key the user has to verify now: the changed key when there is one.
  Uint8List get keyToVerify => unb64(changedIdentityPubkey ?? identityPubkey);

  /// The ML-DSA-65 key the user has to verify now: the changed key when there is one.
  Uint8List get pqKeyToVerify =>
      unb64(changedPqIdentityPubkey ?? pqIdentityPubkey);

  PinnedIdentity _withChange(PinnedIdentity presented) => PinnedIdentity(
    accountId: accountId,
    lisoId: lisoId,
    identityPubkey: identityPubkey,
    pqIdentityPubkey: pqIdentityPubkey,
    pqSharingPubkey: pqSharingPubkey,
    verified: verified,
    changedLisoId: presented.lisoId,
    changedIdentityPubkey: presented.identityPubkey,
    changedPqIdentityPubkey: presented.pqIdentityPubkey,
    changedPqSharingPubkey: presented.pqSharingPubkey,
  );

  Map<String, Object?> toJson() => {
    'account_id': accountId,
    'liso_id': lisoId,
    'identity_pubkey': identityPubkey,
    'pq_identity_pubkey': pqIdentityPubkey,
    'pq_sharing_pubkey': pqSharingPubkey,
    'verified': verified,
    if (changedIdentityPubkey != null) ...{
      'changed_liso_id': changedLisoId,
      'changed_identity_pubkey': changedIdentityPubkey,
      'changed_pq_identity_pubkey': changedPqIdentityPubkey,
      'changed_pq_sharing_pubkey': changedPqSharingPubkey,
    },
  };
}

/// The server presented a key for an account that differs from the pinned one. The new key is
/// recorded as [IdentityTrust.changed] and refused until the user re-verifies.
class LisoIdentityChangedException extends LisoSecurityException {
  const LisoIdentityChangedException(this.accountId)
    : super(
        'identity key changed since it was pinned; verify the new Safety Number',
      );
  final String accountId;
}

/// Trust-on-first-use directory of other accounts' identity keys (stored in LocalStore meta).
///
/// A key fetched from the server is checked against its Liso ID (a hash of the identity key) and
/// pinned as [IdentityTrust.unverified]; comparing the Safety Number ([markVerified]) or typing
/// the Liso ID makes it [IdentityTrust.verified]. A later lookup that returns a different key
/// records it as [IdentityTrust.changed] and raises [LisoIdentityChangedException]; until the
/// user verifies the new Safety Number, [opener] refuses vault keys signed by that account.
class IdentityDirectory {
  IdentityDirectory({required this.store, this.api});

  static const String metaKey = 'identities';

  final LocalStore store;
  final ApiClient? api;
  Map<String, PinnedIdentity>? _cache;

  Future<Map<String, PinnedIdentity>> _all() async {
    final c = _cache;
    if (c != null) return c;
    final s = await store.getMeta(metaKey);
    final m = <String, PinnedIdentity>{};
    if (s != null) {
      for (final e in (jsonDecode(s) as Map<String, Object?>).entries) {
        m[e.key] = PinnedIdentity.fromJson(e.value! as Map<String, Object?>);
      }
    }
    return _cache = m;
  }

  Future<void> _save() async {
    final m = await _all();
    await store.putMeta(
      metaKey,
      jsonEncode({for (final e in m.entries) e.key: e.value.toJson()}),
    );
  }

  Future<PinnedIdentity?> pinned(String accountId) async =>
      (await _all())[accountId];

  Future<List<PinnedIdentity>> all() async => (await _all()).values.toList();

  /// Pins [id]. When another key is already pinned, records [id] as the changed key and
  /// throws [LisoIdentityChangedException].
  Future<PinnedIdentity> pin(PinnedIdentity id) async {
    if (wireLisoId(id.identityKey, id.pqIdentityKey) != id.lisoId) {
      throw const LisoSecurityException('Liso ID does not match identity keys');
    }
    final m = await _all();
    final old = m[id.accountId];
    if (old != null) {
      if (old.identityPubkey != id.identityPubkey ||
          old.pqIdentityPubkey != id.pqIdentityPubkey ||
          old.pqSharingPubkey != id.pqSharingPubkey) {
        if (old.changedIdentityPubkey != id.identityPubkey ||
            old.changedPqIdentityPubkey != id.pqIdentityPubkey ||
            old.changedPqSharingPubkey != id.pqSharingPubkey) {
          m[id.accountId] = old._withChange(id);
          await _save();
        }
        throw LisoIdentityChangedException(id.accountId);
      }
      if (old.trust == IdentityTrust.changed) {
        // The server is back to the pinned key; the unverified change stays visible.
        return old;
      }
      if (old.verified || !id.verified) return old;
    }
    m[id.accountId] = id;
    await _save();
    return id;
  }

  /// Verification state of [accountId], or null when nothing is pinned.
  Future<IdentityTrust?> trust(String accountId) async =>
      (await pinned(accountId))?.trust;

  /// Marks a pinned identity as verified after the user compared the Safety Number of
  /// [PinnedIdentity.keyToVerify] / [PinnedIdentity.pqKeyToVerify]. For a
  /// [IdentityTrust.changed] identity this accepts the new keys in place of the old ones.
  Future<void> markVerified(String accountId) async {
    final m = await _all();
    final old = m[accountId];
    if (old == null) throw LisoNotFoundException('unknown account $accountId');
    final changed = old.changedIdentityPubkey != null;
    m[accountId] = PinnedIdentity(
      accountId: old.accountId,
      lisoId: changed ? old.changedLisoId! : old.lisoId,
      identityPubkey: changed ? old.changedIdentityPubkey! : old.identityPubkey,
      pqIdentityPubkey: changed
          ? old.changedPqIdentityPubkey!
          : old.pqIdentityPubkey,
      pqSharingPubkey: changed
          ? old.changedPqSharingPubkey!
          : old.pqSharingPubkey,
      verified: true,
    );
    await _save();
  }

  /// Verifies the cross-signed v2 key binding (SPEC §8.4) and hybrid Liso ID (SPEC §9.2)
  /// on an [AccountLookupResponse].
  void _verifyLookup(AccountLookupResponse r) {
    if (!verifyKeyBinding(
      accountId: r.accountId,
      identityPubkey: r.identityPubkey,
      pqSharingPubkey: r.pqSharingPubkey,
      pqIdentityPubkey: r.pqIdentityPubkey,
      keyBindingSig: r.keyBindingSig,
      pqKeyBindingSig: r.pqKeyBindingSig,
    )) {
      throw const LisoSecurityException(
        'account key binding signature verification failed',
      );
    }
    final Uint8List edPk;
    final Uint8List pqPk;
    try {
      edPk = unb64(r.identityPubkey);
      pqPk = unb64(r.pqIdentityPubkey);
    } on cr.LisoCryptoException {
      throw const LisoSecurityException('malformed identity keys in lookup');
    }
    if (wireLisoId(edPk, pqPk) != r.lisoId) {
      throw const LisoSecurityException(
        'server returned keys that do not match the Liso ID',
      );
    }
  }

  /// Fetches [accountId]'s current keys from the server, verifies both key-binding signatures
  /// and hybrid Liso ID, and compares them with the pin (TOFU for an unknown account).
  /// Throws [LisoIdentityChangedException] when they differ.
  Future<PinnedIdentity> refresh(String accountId) async {
    final r = await _api.lookup(accountId: accountId);
    if (r.accountId != accountId) {
      throw const LisoSecurityException('lookup returned another account');
    }
    _verifyLookup(r);
    return pin(
      PinnedIdentity(
        accountId: r.accountId,
        lisoId: r.lisoId,
        identityPubkey: r.identityPubkey,
        pqIdentityPubkey: r.pqIdentityPubkey,
        pqSharingPubkey: r.pqSharingPubkey,
      ),
    );
  }

  ApiClient get _api =>
      api ?? (throw const LisoStateException('no server (local-only mode)'));

  /// Looks up an account by the Liso ID the user typed. Both key-binding signatures and the
  /// hybrid Liso ID are verified; because the Liso ID hashes both identity keys, a match proves
  /// them and pins the account as verified.
  Future<PinnedIdentity> lookupLisoId(String lisoId) async {
    final wire = lisoId.replaceAll('-', '').replaceAll(' ', '').toUpperCase();
    final r = await _api.lookup(lisoId: wire);
    _verifyLookup(r);
    if (r.lisoId != wire) {
      throw const LisoSecurityException(
        'server returned a key that does not match the Liso ID',
      );
    }
    return pin(
      PinnedIdentity(
        accountId: r.accountId,
        lisoId: wire,
        identityPubkey: r.identityPubkey,
        pqIdentityPubkey: r.pqIdentityPubkey,
        pqSharingPubkey: r.pqSharingPubkey,
        verified: true,
      ),
    );
  }

  /// Returns the pinned identity of [accountId], fetching and pinning it (TOFU) if unknown.
  Future<PinnedIdentity> resolve(String accountId) async {
    final p = await pinned(accountId);
    if (p != null) return p;
    return refresh(accountId);
  }

  /// Safety Number v2 between ([mineEd], [minePq]) and [accountId]'s keys to verify
  /// (SPEC §9.1): the pinned keys, or the changed keys while the identity is
  /// [IdentityTrust.changed].
  Future<String> safetyNumber(
    Uint8List mineEd,
    Uint8List minePq,
    String accountId,
  ) async {
    final p = await resolve(accountId);
    return cr.safetyNumberV2(mineEd, minePq, p.keyToVerify, p.pqKeyToVerify);
  }

  /// A [SharedGrantOpener] that tries the vault's owner and admins (and whoever invited us) as
  /// signers of a shared vault key entry. Verified signers are tried first; a signer whose key
  /// [IdentityTrust.changed] is never used. Under Audit C6d (D3 default), when
  /// [requireVerifiedSigners] is false, unverified TOFU signers are allowed without blocking and
  /// [onUnverifiedSigner] is called so the caller can surface a warning. When
  /// [requireVerifiedSigners] is true, unverified TOFU signers are refused until verified
  /// out-of-band via Safety Number v2 or Liso ID. When no pinned signer opens the entry, the
  /// candidates' keys are re-fetched so a changed key is recorded and reported instead of failing
  /// silently.
  SharedGrantOpener opener(
    AccountKeys me, {
    bool requireVerifiedSigners = false,
    void Function(String vaultId, int epoch, PinnedIdentity signer)?
    onUnverifiedSigner,
  }) => (vault, epoch, entry) async {
    final candidates = <String>{vault.ownerAccountId};
    try {
      final members = await _api.members(vault.vaultId);
      for (final m in members.members) {
        if (m.role == VaultRole.owner || m.role == VaultRole.admin) {
          candidates.add(m.accountId);
        }
        if (m.accountId == me.accountId && m.invitedBy != null) {
          candidates.add(m.invitedBy!);
        }
      }
    } on LisoSdkException {
      // offline: try the owner only
    }
    candidates.remove(me.accountId);
    final signers = <PinnedIdentity>[];
    for (final id in candidates) {
      try {
        signers.add(await resolve(id));
      } on LisoSdkException {
        continue;
      }
    }
    signers.sort(
      (a, b) => (a.trust == IdentityTrust.verified ? 0 : 1).compareTo(
        b.trust == IdentityTrust.verified ? 0 : 1,
      ),
    );
    Uint8List? tryOpen(PinnedIdentity signer) {
      if (signer.trust == IdentityTrust.changed) return null;
      if (requireVerifiedSigners && signer.trust != IdentityTrust.verified) {
        return null;
      }
      try {
        return openSharedVaultKeyEntry(
          vaultId: vault.vaultId,
          epoch: epoch,
          entry: entry,
          signerIdentityPublicKey: signer.identityKey,
          signerPqIdentityPublicKey: signer.pqIdentityKey,
          recipientIdentityPublicKey: me.identityPublicKey,
          recipientPqSharingPublicKey: me.pqSharingPublicKey,
          recipientPqSharingSecretKey: me.keyset.pqSharingSecretKey,
        );
      } on LisoSecurityException {
        return null;
      }
    }

    for (final s in signers) {
      final k = tryOpen(s);
      if (k != null) {
        if (s.trust == IdentityTrust.unverified) {
          onUnverifiedSigner?.call(vault.vaultId, epoch, s);
        }
        return k;
      }
    }
    // Maybe a signer's key changed (account recovery on their side, or a hostile server).
    // Record it so the UI shows "changed"; keys it signed stay refused until re-verified.
    String? changedSigner;
    for (final s in signers) {
      if (s.trust == IdentityTrust.changed) {
        changedSigner ??= s.accountId;
        continue;
      }
      try {
        await refresh(s.accountId);
      } on LisoIdentityChangedException {
        changedSigner ??= s.accountId;
      } on LisoSdkException {
        continue;
      }
    }
    if (changedSigner != null) {
      throw LisoIdentityChangedException(changedSigner);
    }
    throw LisoSecurityException(
      'no trusted signer for vault ${vault.vaultId} epoch $epoch',
    );
  };
}
