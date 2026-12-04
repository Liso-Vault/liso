// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../account/identity_directory.dart';
import '../core/errors.dart';
import '../core/ids.dart';
import '../core/wire_formats.dart';
import '../liso.dart';
import '../transport/api_client.dart';
import '../vault/keyring.dart';
import '../vault/vault_engine.dart';
import 'exports.dart';

/// Owner decisions for emergency access (mirrored by the server).
abstract final class EmergencyLimits {
  static const int maxContacts = 5;
  static const int minWaitDays = 1;
  static const int maxWaitDays = 30;
  static const int defaultWaitDays = 7;

  /// Entries per upload request (server `EMERGENCY_LIMITS.maxKeysPerRequest`).
  static const int keysPerRequest = 100;
}

/// One of the grantor's vaults as the trusted contact sees it: decrypted, in memory only,
/// never stored and never writable.
class EmergencyVaultSnapshot {
  EmergencyVaultSnapshot({
    required this.vaultId,
    required this.kind,
    required this.name,
    required this.records,
    required this.unreadable,
  });

  final String vaultId;
  final String kind;

  /// From the vault's `vault_meta` record, if it could be read.
  final String? name;

  /// Live (non-deleted) records: record id and payload.
  final List<(String, RecordPayload)> records;

  /// Records that did not decrypt (missing epoch key, tampering) and are left out.
  final int unreadable;

  Iterable<ItemRecord> get items => records
      .map((r) => r.$2)
      .whereType<ItemRecord>()
      .where((i) => i.trashedAt == null);
}

/// A read-only copy of a grantor's vaults, opened through a released grant.
class EmergencySnapshot {
  EmergencySnapshot({
    required this.grant,
    required this.grantor,
    required this.vaults,
    required this.openedAt,
  });

  final EmergencyGrant grant;
  final PinnedIdentity grantor;
  final List<EmergencyVaultSnapshot> vaults;
  final int openedAt;

  /// As a `.liso` export bundle (encrypt it with [ExportService.encryptBundleAsync]).
  LisoExportBundle toExportBundle() => LisoExportBundle(
    exportedAt: openedAt,
    vaults: [
      for (final v in vaults)
        ExportedVault(
          vaultId: v.vaultId,
          kind: v.kind,
          name: v.name,
          records: v.records,
        ),
    ],
  );
}

/// Emergency access, view only (Bitwarden-style; SPEC §15.9). Server accounts only.
///
/// Grantor: [invite] a trusted contact by Liso ID, [confirm] once they accepted (after comparing
/// the Safety Number), keep their keys current with [syncKeys] (new vaults and key epochs),
/// [approve] or [reject] a request, [revoke] at any time, and [rotateOwnedVaults] after access
/// was used.
///
/// Trusted contact: [accept], [request] access, and once the server released it, [open] a
/// read-only, in-memory [EmergencySnapshot] of the grantor's owned vaults (export with
/// [EmergencySnapshot.toExportBundle]). Nothing here writes to the grantor's vaults: the server
/// exposes no write path for a grant, and the snapshot is plain data outside the vault engine.
class EmergencyAccessService {
  EmergencyAccessService(this.liso);

  final Liso liso;

  ApiClient get _api => liso.requireApi;

  // ------------------------------------------------------------------ shared helpers

  /// Safety Number v2 between this account and [accountId] (compare before confirming/opening).
  Future<String> safetyNumber(String accountId) => liso.identities.safetyNumber(
    liso.keys.identityPublicKey,
    liso.keys.pqIdentityPublicKey,
    accountId,
  );

  Future<PinnedIdentity> identity(String accountId) =>
      liso.identities.resolve(accountId);

  /// Records that the user compared the Safety Number with [accountId] and it matched.
  Future<void> markVerified(String accountId) async {
    await liso.identities.resolve(accountId);
    await liso.identities.markVerified(accountId);
  }

  /// Vaults this account owns on the server (the ones emergency access covers).
  List<String> ownedVaultIds() => [
    for (final v in liso.engine.vaults)
      if (!v.localOnly && v.ownerAccountId == liso.accountId) v.vaultId,
  ];

  // ------------------------------------------------------------------ grantor

  /// Trusted contacts (grants where this account is the grantor).
  Future<List<EmergencyGrant>> contacts() => _api.emergencyContacts();

  /// Names the account behind [lisoId] as a trusted contact. Typing the Liso ID proves the
  /// contact's identity key (it is pinned as verified).
  Future<EmergencyGrant> invite(
    String lisoId, {
    int waitDays = EmergencyLimits.defaultWaitDays,
  }) async {
    _checkWait(waitDays);
    final contact = await liso.identities.lookupLisoId(lisoId);
    if (contact.accountId == liso.accountId) {
      throw const LisoStateException('you cannot be your own trusted contact');
    }
    return _api.emergencyInvite(
      EmergencyInviteRequest(
        granteeAccountId: contact.accountId,
        waitDays: waitDays,
      ),
    );
  }

  Future<EmergencyGrant> setWaitDays(String grantId, int waitDays) {
    _checkWait(waitDays);
    return _api.emergencyWait(grantId, waitDays);
  }

  /// Confirms an accepted contact: seals every key of every owned vault to them. Refuses
  /// unless their identity is verified (Safety Number compared, or Liso ID typed) and unchanged.
  Future<EmergencyGrant> confirm(EmergencyGrant grant) async {
    if (grant.grantorAccountId != liso.accountId) {
      throw const LisoStateException('not your trusted contact');
    }
    final contact = await _verifiedContact(grant.granteeAccountId);
    final entries = _entriesFor(contact, ownedVaultIds(), const {});
    final first = entries.take(EmergencyLimits.keysPerRequest).toList();
    var out = await _api.emergencyConfirm(grant.grantId, first);
    for (
      var i = EmergencyLimits.keysPerRequest;
      i < entries.length;
      i += EmergencyLimits.keysPerRequest
    ) {
      out = await _api.emergencyKeys(
        grant.grantId,
        entries.skip(i).take(EmergencyLimits.keysPerRequest).toList(),
      );
    }
    return out;
  }

  /// Uploads keys the server is missing for confirmed grants (vaults created or keys rotated
  /// since). Skips contacts whose identity is no longer verified or changed. Returns the
  /// number of entries uploaded. Safe to call often; does nothing when everything is current.
  Future<int> syncKeys({List<EmergencyGrant>? grants}) async {
    if (liso.isLocalOnly || !liso.isUnlocked) return 0;
    final owned = ownedVaultIds();
    var n = 0;
    for (final g in grants ?? await contacts()) {
      if (g.grantorAccountId != liso.accountId ||
          g.status == EmergencyStatus.invited ||
          g.status == EmergencyStatus.accepted) {
        continue;
      }
      final PinnedIdentity contact;
      try {
        contact = await _verifiedContact(g.granteeAccountId);
      } on LisoSecurityException {
        continue;
      }
      final have = {
        for (final k in g.keys ?? const <EmergencyKeyRef>[])
          '${k.vaultId}/${k.epoch}',
      };
      final missing = _entriesFor(contact, owned, have);
      for (var i = 0; i < missing.length; i += EmergencyLimits.keysPerRequest) {
        await _api.emergencyKeys(
          g.grantId,
          missing.skip(i).take(EmergencyLimits.keysPerRequest).toList(),
        );
      }
      n += missing.length;
    }
    return n;
  }

  Future<EmergencyGrant> approve(String grantId) =>
      _api.emergencyApprove(grantId);

  Future<EmergencyGrant> reject(String grantId) =>
      _api.emergencyReject(grantId);

  /// Removes the contact and deletes every key sealed to them on the server.
  Future<void> revoke(String grantId) => _api.emergencyRevoke(grantId);

  /// After access was used: rotates the key of every owned vault (new epoch, old records
  /// re-encrypted in the background) so what the contact received stops covering new data.
  /// Returns the vaults that could not be rotated (for example offline).
  Future<List<String>> rotateOwnedVaults() async {
    final failed = <String>[];
    for (final id in ownedVaultIds()) {
      try {
        await liso.sharing.rotateKey(id);
      } on LisoSdkException {
        failed.add(id);
      }
    }
    return failed;
  }

  Future<PinnedIdentity> _verifiedContact(String accountId) async {
    final p = await liso.identities.resolve(accountId);
    if (p.trust != IdentityTrust.verified) {
      throw const LisoSecurityException(
        "compare the trusted contact's Safety Number first",
      );
    }
    return p;
  }

  List<EmergencyKeyEntry> _entriesFor(
    PinnedIdentity contact,
    List<String> vaultIds,
    Set<String> have,
  ) {
    final k = liso.keys;
    return [
      for (final vaultId in vaultIds)
        for (final epoch in liso.keyring.epochs(vaultId))
          if (!have.contains('$vaultId/$epoch'))
            EmergencyKeyEntry(
              vaultId: vaultId,
              epoch: epoch,
              entry: sharedVaultKeyEntry(
                vaultId: vaultId,
                epoch: epoch,
                vaultKey: liso.keyring.epoch(vaultId, epoch).vaultKey,
                signerIdentityPublicKey: k.identityPublicKey,
                signerIdentitySecretKey: k.keyset.identitySecretKey,
                signerPqIdentityPublicKey: k.pqIdentityPublicKey,
                signerPqIdentitySecretKey: k.keyset.pqIdentitySecretKey,
                recipientIdentityPublicKey: contact.identityKey,
                recipientPqSharingPublicKey: contact.pqSharingKey,
              ),
            ),
    ];
  }

  static void _checkWait(int days) {
    if (days < EmergencyLimits.minWaitDays ||
        days > EmergencyLimits.maxWaitDays) {
      throw ArgumentError.value(days, 'waitDays', 'must be 1..30');
    }
  }

  // ------------------------------------------------------------------ trusted contact

  /// Grants where this account is the trusted contact.
  Future<List<EmergencyGrant>> granted() => _api.emergencyGranted();

  Future<EmergencyGrant> accept(String grantId) =>
      _api.emergencyAccept(grantId);

  /// Asks for access; it opens when the grantor approves or the wait passes without a
  /// rejection.
  Future<EmergencyGrant> request(String grantId) =>
      _api.emergencyRequest(grantId);

  /// Stops being this grantor's trusted contact.
  Future<void> leave(String grantId) => _api.emergencyLeave(grantId);

  /// Opens a released grant: fetches the sealed keys, checks each signature against the
  /// grantor's pinned identity key (refused while it [IdentityTrust.changed]), and decrypts
  /// the vaults into memory. Keys are wiped before this returns.
  Future<EmergencySnapshot> open(EmergencyGrant grant) async {
    if (grant.granteeAccountId != liso.accountId) {
      throw const LisoStateException('this grant is not for this account');
    }
    final grantor = await liso.identities.resolve(grant.grantorAccountId);
    if (grantor.trust == IdentityTrust.changed) {
      throw LisoIdentityChangedException(grant.grantorAccountId);
    }
    final released = await _api.emergencyVaults(grant.grantId);
    if (released.grantorAccountId != grant.grantorAccountId) {
      throw const LisoSecurityException('grant belongs to another account');
    }
    final k = liso.keys;
    final out = <EmergencyVaultSnapshot>[];
    for (final v in released.vaults) {
      final keys = <int, EpochKeys>{};
      try {
        for (final e in v.sealedVaultKeys.entries) {
          final epoch = int.parse(e.key);
          final key = openSharedVaultKeyEntry(
            vaultId: v.vaultId,
            epoch: epoch,
            entry: e.value,
            signerIdentityPublicKey: grantor.identityKey,
            signerPqIdentityPublicKey: grantor.pqIdentityKey,
            recipientIdentityPublicKey: k.identityPublicKey,
            recipientPqSharingPublicKey: k.pqSharingPublicKey,
            recipientPqSharingSecretKey: k.keyset.pqSharingSecretKey,
          );
          keys[epoch] = EpochKeys(epoch, key);
        }
        out.add(await _readVault(grant.grantId, v, keys));
      } finally {
        for (final e in keys.values) {
          e.dispose();
        }
      }
    }
    return EmergencySnapshot(
      grant: grant,
      grantor: grantor,
      vaults: out,
      openedAt: liso.clock.nowMs(),
    );
  }

  Future<EmergencyVaultSnapshot> _readVault(
    String grantId,
    EmergencyVault v,
    Map<int, EpochKeys> keys,
  ) async {
    final latest = <String, VaultRecord>{};
    var since = 0;
    while (true) {
      final page = await _api.emergencyChanges(
        grantId,
        v.vaultId,
        since: since,
      );
      for (final r in page.records) {
        latest[r.recordId] = r;
      }
      if (!page.hasMore || page.nextSince <= since) break;
      since = page.nextSince;
    }
    final records = <(String, RecordPayload)>[];
    String? name;
    var unreadable = 0;
    for (final r in latest.values) {
      final ct = r.ciphertext;
      if (ct == null || r.deletedAt != null) continue;
      final epochKeys = keys[r.keyEpoch];
      if (epochKeys == null) {
        unreadable++;
        continue;
      }
      try {
        final p = openRecord(
          epochKeys,
          vaultId: v.vaultId,
          recordId: r.recordId,
          recordType: r.recordType,
          rev: r.rev,
          blob: unb64(ct),
        );
        if (p is VaultMetaRecord) name = p.nameValue;
        records.add((r.recordId, p));
      } on cr.LisoCryptoException {
        unreadable++;
      } on RecordCodecException {
        unreadable++;
      }
    }
    return EmergencyVaultSnapshot(
      vaultId: v.vaultId,
      kind: v.kind.wire,
      name: name,
      records: records,
      unreadable: unreadable,
    );
  }
}
