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

/// Another account's public keys as this device pinned them.
class PinnedIdentity {
  const PinnedIdentity({
    required this.accountId,
    required this.lisoId,
    required this.identityPubkey,
    required this.sharingPubkey,
    this.verified = false,
    this.changedLisoId,
    this.changedIdentityPubkey,
    this.changedSharingPubkey,
  });

  factory PinnedIdentity.fromJson(Map<String, Object?> j) => PinnedIdentity(
    accountId: j['account_id']! as String,
    lisoId: j['liso_id']! as String,
    identityPubkey: j['identity_pubkey']! as String,
    sharingPubkey: j['sharing_pubkey']! as String,
    verified: j['verified'] == true,
    changedLisoId: j['changed_liso_id'] as String?,
    changedIdentityPubkey: j['changed_identity_pubkey'] as String?,
    changedSharingPubkey: j['changed_sharing_pubkey'] as String?,
  );

  final String accountId;

  /// Wire form (no dashes); [displayLisoId] formats it.
  final String lisoId;
  final String identityPubkey;
  final String sharingPubkey;

  /// True when the user compared the Safety Number or typed the Liso ID (which is a hash of
  /// the identity key, so a match proves the key).
  final bool verified;

  /// The different key the server presented later (see [IdentityTrust.changed]).
  final String? changedLisoId;
  final String? changedIdentityPubkey;
  final String? changedSharingPubkey;

  IdentityTrust get trust => changedIdentityPubkey != null
      ? IdentityTrust.changed
      : verified
      ? IdentityTrust.verified
      : IdentityTrust.unverified;

  Uint8List get identityKey => unb64(identityPubkey);
  Uint8List get sharingKey => unb64(sharingPubkey);

  /// The key the user has to verify now: the changed key when there is one.
  Uint8List get keyToVerify => unb64(changedIdentityPubkey ?? identityPubkey);

  PinnedIdentity _withChange(PinnedIdentity presented) => PinnedIdentity(
    accountId: accountId,
    lisoId: lisoId,
    identityPubkey: identityPubkey,
    sharingPubkey: sharingPubkey,
    verified: verified,
    changedLisoId: presented.lisoId,
    changedIdentityPubkey: presented.identityPubkey,
    changedSharingPubkey: presented.sharingPubkey,
  );

  Map<String, Object?> toJson() => {
    'account_id': accountId,
    'liso_id': lisoId,
    'identity_pubkey': identityPubkey,
    'sharing_pubkey': sharingPubkey,
    'verified': verified,
    if (changedIdentityPubkey != null) ...{
      'changed_liso_id': changedLisoId,
      'changed_identity_pubkey': changedIdentityPubkey,
      'changed_sharing_pubkey': changedSharingPubkey,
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
    if (wireLisoId(id.identityKey) != id.lisoId) {
      throw const LisoSecurityException('Liso ID does not match identity key');
    }
    final m = await _all();
    final old = m[id.accountId];
    if (old != null) {
      if (old.identityPubkey != id.identityPubkey ||
          old.sharingPubkey != id.sharingPubkey) {
        if (old.changedIdentityPubkey != id.identityPubkey ||
            old.changedSharingPubkey != id.sharingPubkey) {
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
  /// [PinnedIdentity.keyToVerify]. For a [IdentityTrust.changed] identity this accepts the new
  /// key in place of the old one.
  Future<void> markVerified(String accountId) async {
    final m = await _all();
    final old = m[accountId];
    if (old == null) throw LisoNotFoundException('unknown account $accountId');
    final changed = old.changedIdentityPubkey != null;
    m[accountId] = PinnedIdentity(
      accountId: old.accountId,
      lisoId: changed ? old.changedLisoId! : old.lisoId,
      identityPubkey: changed ? old.changedIdentityPubkey! : old.identityPubkey,
      sharingPubkey: changed ? old.changedSharingPubkey! : old.sharingPubkey,
      verified: true,
    );
    await _save();
  }

  /// Fetches [accountId]'s current keys from the server and compares them with the pin (TOFU
  /// for an unknown account). Throws [LisoIdentityChangedException] when they differ.
  Future<PinnedIdentity> refresh(String accountId) async {
    final r = await _api.lookup(accountId: accountId);
    if (r.accountId != accountId) {
      throw const LisoSecurityException('lookup returned another account');
    }
    return pin(
      PinnedIdentity(
        accountId: r.accountId,
        lisoId: r.lisoId,
        identityPubkey: r.identityPubkey,
        sharingPubkey: r.sharingPubkey,
      ),
    );
  }

  ApiClient get _api =>
      api ?? (throw const LisoStateException('no server (local-only mode)'));

  /// Looks up an account by the Liso ID the user typed. The returned key is proven by the ID
  /// itself, so it is pinned as verified.
  Future<PinnedIdentity> lookupLisoId(String lisoId) async {
    final wire = lisoId.replaceAll('-', '').replaceAll(' ', '').toUpperCase();
    final r = await _api.lookup(lisoId: wire);
    if (wireLisoId(unb64(r.identityPubkey)) != wire) {
      throw const LisoSecurityException(
        'server returned a key that does not match the Liso ID',
      );
    }
    return pin(
      PinnedIdentity(
        accountId: r.accountId,
        lisoId: wire,
        identityPubkey: r.identityPubkey,
        sharingPubkey: r.sharingPubkey,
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

  /// Safety Number between [mine] and [accountId]'s key to verify (SPEC §9.1): the pinned key,
  /// or the changed key while the identity is [IdentityTrust.changed].
  Future<String> safetyNumber(Uint8List mine, String accountId) async {
    final p = await resolve(accountId);
    return cr.safetyNumber(mine, p.keyToVerify);
  }

  /// A [SharedGrantOpener] that tries the vault's owner and admins (and whoever invited us) as
  /// signers of a shared vault key entry. Verified signers are tried first; a signer whose key
  /// [IdentityTrust.changed] is never used. When [requireVerifiedSigners] is true (C6d strict
  /// mode), unverified TOFU signers are also refused until verified out-of-band via Safety
  /// Number or Liso ID. When no pinned signer opens the entry, the candidates' keys are
  /// re-fetched so a changed key is recorded and reported instead of failing silently.
  SharedGrantOpener opener(
    AccountKeys me, {
    bool requireVerifiedSigners = false,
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
          recipientIdentityPublicKey: me.identityPublicKey,
          recipientSharingPublicKey: me.sharingPublicKey,
          recipientSharingSecretKey: me.keyset.sharingSecretKey,
        );
      } on LisoSecurityException {
        return null;
      }
    }

    for (final s in signers) {
      final k = tryOpen(s);
      if (k != null) return k;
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
