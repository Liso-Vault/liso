// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../account/identity_directory.dart';
import '../core/errors.dart';
import '../core/ids.dart';
import '../core/wire_formats.dart';
import '../liso.dart';
import '../store/local_store.dart';
import '../sync/sync_engine.dart';
import '../transport/api_client.dart';

/// A pending invite after its signature and every sealed key were verified against the
/// inviter's pinned identity key.
class VerifiedInvite {
  const VerifiedInvite({
    required this.invite,
    required this.inviter,
    required this.safetyNumber,
  });

  final VaultInvite invite;
  final PinnedIdentity inviter;

  /// Compare with the inviter (in person or on a call) before accepting.
  final String safetyNumber;
}

/// Shared vaults (PLAN §5.4): sealed-box + signature invites, accept, Safety Numbers, roles,
/// member removal with key rotation and background re-encryption.
class SharingService {
  SharingService(this.liso);

  final Liso liso;

  ApiClient get _api => liso.requireApi;

  /// Creates a shared vault owned by this account.
  Future<String> createSharedVault(
    String name, {
    String description = '',
  }) async {
    final k = liso.keys;
    final vaultId = newUuidV7(clock: liso.clock);
    final vk = cr.generateKey();
    try {
      final entry = sharedVaultKeyEntry(
        vaultId: vaultId,
        epoch: 1,
        vaultKey: vk,
        signerIdentityPublicKey: k.identityPublicKey,
        signerIdentitySecretKey: k.keyset.identitySecretKey,
        signerPqIdentityPublicKey: k.pqIdentityPublicKey,
        signerPqIdentitySecretKey: k.keyset.pqIdentitySecretKey,
        recipientIdentityPublicKey: k.identityPublicKey,
        recipientPqSharingPublicKey: k.pqSharingPublicKey,
      );
      final d = await _api.createVault(
        VaultCreateRequest(
          vaultId: vaultId,
          kind: VaultKind.shared,
          sealedVaultKeys: {'1': entry},
        ),
      );
      await liso.engine.upsertVault(storedVaultFromDetail(d));
    } finally {
      cr.wipe(vk);
    }
    await liso.engine.put(
      vaultId,
      VaultMetaRecord(
        schema: LisoRecordSchemas.vaultMeta,
        nameValue: name,
        icon: null,
        color: null,
        description: description,
        updatedAt: liso.clock.nowMs(),
      ),
    );
    return vaultId;
  }

  /// The vault's name from its `vault_meta` record.
  String? vaultName(String vaultId) {
    final p = liso.engine
        .get(vaultId, LisoSingletonRecordIds.vaultMeta)
        ?.payload;
    return p is VaultMetaRecord ? p.nameValue : null;
  }

  /// Safety Number v2 between this account and [accountId] (the changed key while
  /// [trust] is [IdentityTrust.changed]).
  Future<String> safetyNumber(String accountId) => liso.identities.safetyNumber(
    liso.keys.identityPublicKey,
    liso.keys.pqIdentityPublicKey,
    accountId,
  );

  /// Verification state of [accountId]'s identity key, pinning it on first use.
  Future<IdentityTrust> trust(String accountId) async =>
      (await liso.identities.resolve(accountId)).trust;

  /// Records that the user compared [safetyNumber] with [accountId] and it matched. For a
  /// changed identity this accepts the new key, so key rotations it signs open again.
  Future<void> markVerified(String accountId) async {
    await liso.identities.resolve(accountId);
    await liso.identities.markVerified(accountId);
  }

  /// Invites the account behind [lisoId] (which proves its identity key) with [role]. Seals
  /// every epoch key this device holds so the invitee can read records not yet re-encrypted.
  Future<VaultMembersResponse> invite(
    String vaultId,
    String lisoId, {
    VaultRole role = VaultRole.editor,
  }) async {
    final invitee = await liso.identities.lookupLisoId(lisoId);
    final k = liso.keys;
    final v = liso.engine.vault(vaultId);
    final sealed = <String, String>{};
    for (final epoch in liso.keyring.epochs(vaultId)) {
      sealed['$epoch'] = sharedVaultKeyEntry(
        vaultId: vaultId,
        epoch: epoch,
        vaultKey: liso.keyring.epoch(vaultId, epoch).vaultKey,
        signerIdentityPublicKey: k.identityPublicKey,
        signerIdentitySecretKey: k.keyset.identitySecretKey,
        signerPqIdentityPublicKey: k.pqIdentityPublicKey,
        signerPqIdentitySecretKey: k.keyset.pqIdentitySecretKey,
        recipientIdentityPublicKey: invitee.identityKey,
        recipientPqSharingPublicKey: invitee.pqSharingKey,
      );
    }
    if (!sealed.containsKey('${v.currentEpoch}')) {
      throw LisoLockedException('no key for the current epoch of $vaultId');
    }
    final createdAt = liso.clock.nowMs();
    final st = VaultInviteStatement(
      vaultId: vaultId,
      inviterAccountId: k.accountId,
      inviteeAccountId: invitee.accountId,
      role: role,
      sealedVaultKeys: sealed,
      createdAt: createdAt,
    );
    final msg = signingBytes(SignaturePurpose.vaultInvite, st.toJson());
    return _api.invite(
      vaultId,
      VaultInviteRequest(
        inviteeAccountId: invitee.accountId,
        role: role,
        sealedVaultKeys: sealed,
        createdAt: createdAt,
        inviteSig: b64(cr.signDetached(msg, k.keyset.identitySecretKey)),
        pqInviteSig: b64(
          cr.mldsa65Sign(
            msg,
            k.keyset.pqIdentitySecretKey,
            publicKey: k.pqIdentityPublicKey,
          ),
        ),
      ),
    );
  }

  /// Pending invites for this account, each verified (signature, sealed keys) or dropped.
  Future<List<VerifiedInvite>> pendingInvites() async {
    final out = <VerifiedInvite>[];
    for (final inv in await _api.invites()) {
      try {
        out.add(await verifyInvite(inv));
      } on LisoSecurityException {
        // forged or tampered invite: not shown
      }
    }
    return out;
  }

  /// Checks [inv]'s signature and that every sealed key opens and is signed by the inviter.
  Future<VerifiedInvite> verifyInvite(VaultInvite inv) async {
    final k = liso.keys;
    if (inv.inviteeAccountId != k.accountId) {
      throw const LisoSecurityException('invite is for another account');
    }
    final inviter = await liso.identities.resolve(inv.inviterAccountId);
    final st = VaultInviteStatement(
      vaultId: inv.vaultId,
      inviterAccountId: inv.inviterAccountId,
      inviteeAccountId: inv.inviteeAccountId,
      role: inv.role,
      sealedVaultKeys: inv.sealedVaultKeys,
      createdAt: inv.createdAt,
    );
    final msg = signingBytes(SignaturePurpose.vaultInvite, st.toJson());
    final edOk = cr.verifyDetached(
      unb64(inv.inviteSig),
      msg,
      inviter.identityKey,
    );
    final pqOk = cr.mldsa65Verify(
      unb64(inv.pqInviteSig),
      msg,
      inviter.pqIdentityKey,
    );
    if (!edOk || !pqOk) {
      throw const LisoSecurityException('invite signature is invalid');
    }
    for (final e in inv.sealedVaultKeys.entries) {
      final key = openSharedVaultKeyEntry(
        vaultId: inv.vaultId,
        epoch: int.parse(e.key),
        entry: e.value,
        signerIdentityPublicKey: inviter.identityKey,
        signerPqIdentityPublicKey: inviter.pqIdentityKey,
        recipientIdentityPublicKey: k.identityPublicKey,
        recipientPqSharingPublicKey: k.pqSharingPublicKey,
        recipientPqSharingSecretKey: k.keyset.pqSharingSecretKey,
      );
      cr.wipe(key);
    }
    return VerifiedInvite(
      invite: inv,
      inviter: inviter,
      safetyNumber: cr.safetyNumberV2(
        k.identityPublicKey,
        k.pqIdentityPublicKey,
        inviter.identityKey,
        inviter.pqIdentityKey,
      ),
    );
  }

  /// Accepts a verified invite: joins on the server, opens the keys and pulls the records.
  Future<void> acceptInvite(VerifiedInvite v) async {
    final d = await _api.acceptInvite(v.invite.vaultId);
    await liso.engine.upsertVault(storedVaultFromDetail(d));
    await liso.sync?.catchUp(v.invite.vaultId);
  }

  Future<void> declineInvite(String vaultId) => _api.declineInvite(vaultId);

  Future<VaultMembersResponse> members(String vaultId) => _api.members(vaultId);

  Future<VaultMembersResponse> setRole(
    String vaultId,
    String accountId,
    VaultRole role,
  ) => _api.setRole(vaultId, accountId, role);

  /// Leaves a shared vault and drops it locally.
  Future<void> leave(String vaultId) async {
    await _api.leaveVault(vaultId);
    await liso.engine.removeVault(vaultId);
  }

  /// Owner only: deletes the vault for everyone.
  Future<void> deleteVault(String vaultId) async {
    await _api.deleteVault(vaultId);
    await liso.engine.removeVault(vaultId);
  }

  /// Removes [accountId] and rotates the vault key (new epoch sealed to the remaining members),
  /// then re-encrypts old records in the background. The removed member may still hold
  /// plaintext they saw before (documented).
  Future<VaultMembersResponse> removeMember(String vaultId, String accountId) =>
      _rotate(vaultId, remove: accountId);

  /// Rotates the vault key without removing anyone.
  Future<VaultMembersResponse> rotateKey(String vaultId) => _rotate(vaultId);

  Future<VaultMembersResponse> _rotate(String vaultId, {String? remove}) async {
    final k = liso.keys;
    final members = await _api.members(vaultId);
    final newEpoch = members.currentEpoch + 1;
    // A personal vault has only its owner, whose key entry is AMK-wrapped (SPEC §15.4), so
    // rotating it (after emergency access was used) keeps that format.
    final personal = liso.engine.vault(vaultId).kind == VaultKind.personal.wire;
    final vk = cr.generateKey();
    final VaultMembersResponse res;
    try {
      final sealed = <String, String>{};
      for (final m in members.members) {
        if (m.status != MemberStatus.active || m.accountId == remove) continue;
        final Uint8List idPk;
        final Uint8List shPk;
        if (m.accountId == k.accountId) {
          idPk = k.identityPublicKey;
          shPk = k.pqSharingPublicKey;
        } else {
          final p = await liso.identities.resolve(m.accountId);
          idPk = p.identityKey;
          shPk = p.pqSharingKey;
        }
        if (personal && m.accountId == k.accountId) {
          sealed[m.accountId] = personalVaultKeyEntry(
            amk: k.amk,
            vaultId: vaultId,
            vaultKey: vk,
          );
          continue;
        }
        sealed[m.accountId] = sharedVaultKeyEntry(
          vaultId: vaultId,
          epoch: newEpoch,
          vaultKey: vk,
          signerIdentityPublicKey: k.identityPublicKey,
          signerIdentitySecretKey: k.keyset.identitySecretKey,
          signerPqIdentityPublicKey: k.pqIdentityPublicKey,
          signerPqIdentitySecretKey: k.keyset.pqIdentitySecretKey,
          recipientIdentityPublicKey: idPk,
          recipientPqSharingPublicKey: shPk,
        );
      }
      final rotation = KeyRotation(newEpoch: newEpoch, sealedVaultKeys: sealed);
      res = remove == null
          ? await _api.rotateVault(vaultId, rotation)
          : await _api.removeMember(vaultId, remove, rotation);
    } finally {
      cr.wipe(vk);
    }
    await liso.engine.upsertVault(
      storedVaultFromDetail(await _api.vault(vaultId)),
    );
    unawaited(reencryptInBackground(vaultId));
    return res;
  }

  /// Re-encrypts records still under old epochs with the current key and flushes them.
  Future<int> reencryptInBackground(String vaultId) async {
    try {
      final n = await liso.engine.reencryptOldEpochs(vaultId);
      if (n > 0) await liso.sync?.flush(vaultId);
      return n;
    } on LisoSdkException {
      return 0;
    }
  }

  /// Vaults this account can see, with names.
  List<(StoredVault, String?)> vaults() => [
    for (final v in liso.engine.vaults) (v, vaultName(v.vaultId)),
  ];
}
