// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart' as c;
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../core/ids.dart';
import '../core/wire_formats.dart';
import '../store/local_store.dart';

/// Unlocked account secrets: the AMK and the Account Keyset. [dispose] overwrites them.
class AccountKeys {
  AccountKeys({
    required this.accountId,
    required this.amk,
    required this.keyset,
  });

  final String accountId;
  final Uint8List amk;
  final cr.AccountKeyset keyset;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  Uint8List get identityPublicKey => keyset.identityPublicKey;
  Uint8List get pqIdentityPublicKey => keyset.pqIdentityPublicKey;
  Uint8List get pqSharingPublicKey => keyset.pqSharingPublicKey;

  /// Unwraps the keyset (slot `keyset`) with [amk] and checks it matches the account's
  /// published hybrid identity and PQ sharing keys.
  static AccountKeys open({
    required String accountId,
    required Uint8List amk,
    required c.WrappedKey wrappedKeyset,
    String? expectedIdentityPubkey,
    String? expectedPqIdentityPubkey,
    String? expectedPqSharingPubkey,
  }) {
    final raw = cr.unwrapKey(
      wrappingKey: amk,
      wrapped: wrappedKeyFromWire(wrappedKeyset),
      slotType: cr.slotKeyset,
      scopeId: uuidBytes(accountId),
    );
    try {
      final ks = cr.decodeAccountKeyset(raw);
      if (expectedIdentityPubkey != null &&
          b64(ks.identityPublicKey) != expectedIdentityPubkey) {
        cr.wipeAccountKeyset(ks);
        throw const LisoSecurityException(
          'keyset does not match the account identity key',
        );
      }
      if (expectedPqIdentityPubkey != null &&
          b64(ks.pqIdentityPublicKey) != expectedPqIdentityPubkey) {
        cr.wipeAccountKeyset(ks);
        throw const LisoSecurityException(
          'keyset does not match the account post-quantum identity key',
        );
      }
      if (expectedPqSharingPubkey != null &&
          b64(ks.pqSharingPublicKey) != expectedPqSharingPubkey) {
        cr.wipeAccountKeyset(ks);
        throw const LisoSecurityException(
          'keyset does not match the account post-quantum sharing key',
        );
      }
      return AccountKeys(accountId: accountId, amk: amk, keyset: ks);
    } finally {
      cr.wipe(raw);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cr.wipe(amk);
    cr.wipeAccountKeyset(keyset);
  }
}

/// Keys of one vault key epoch.
class EpochKeys {
  EpochKeys(this.epoch, this.vaultKey)
    : recordKey = cr.deriveRecordKey(vaultKey),
      fileWrapKey = cr.deriveFileWrapKey(vaultKey);

  final int epoch;
  final Uint8List vaultKey;
  final Uint8List recordKey;
  final Uint8List fileWrapKey;

  void dispose() {
    cr.wipe(vaultKey);
    cr.wipe(recordKey);
    cr.wipe(fileWrapKey);
  }
}

/// Verifies and opens a shared vault grant (convention 6) whose signer is not yet known;
/// supplied by the sharing layer (it looks up and pins member identity keys).
typedef SharedGrantOpener = Future<Uint8List> Function(
  StoredVault vault,
  int epoch,
  String entry,
);

/// In-memory vault keys for every epoch of every vault. [dispose] overwrites them.
class KeyRing {
  KeyRing(this.account);

  final AccountKeys account;
  final Map<String, Map<int, EpochKeys>> _vaults = {};

  bool hasVault(String vaultId) => _vaults.containsKey(vaultId);

  bool has(String vaultId, int epoch) => _vaults[vaultId]?[epoch] != null;

  EpochKeys epoch(String vaultId, int epoch) {
    final k = _vaults[vaultId]?[epoch];
    if (k == null) {
      throw LisoLockedException('no key for vault $vaultId epoch $epoch');
    }
    return k;
  }

  Iterable<int> epochs(String vaultId) => _vaults[vaultId]?.keys ?? const [];

  void add(String vaultId, int epoch, Uint8List vaultKey) {
    final m = _vaults[vaultId] ??= {};
    m[epoch]?.dispose();
    m[epoch] = EpochKeys(epoch, Uint8List.fromList(vaultKey));
  }

  /// Opens every epoch key of [v]. Personal entries and locally re-wrapped keys need only the
  /// AMK; shared grants go through [openShared] once and are then re-wrapped into
  /// [StoredVault.localKeys]. Returns true when [v] changed (new local keys to persist).
  Future<bool> unlockVault(
    StoredVault v, {
    SharedGrantOpener? openShared,
  }) async {
    var changed = false;
    for (final e in v.sealedKeys.entries) {
      final epoch = int.parse(e.key);
      if (has(v.vaultId, epoch)) continue;
      final local = v.localKeys[e.key];
      Uint8List key;
      if (local != null) {
        key = openPersonalVaultKeyEntry(
          amk: account.amk,
          vaultId: v.vaultId,
          entry: local,
        );
      } else if (v.kind == c.VaultKind.personal.wire) {
        key = openPersonalVaultKeyEntry(
          amk: account.amk,
          vaultId: v.vaultId,
          entry: e.value,
        );
      } else {
        key = await _openSharedSelfFirst(v, epoch, e.value, openShared);
        v.localKeys[e.key] = personalVaultKeyEntry(
          amk: account.amk,
          vaultId: v.vaultId,
          vaultKey: key,
        );
        changed = true;
      }
      add(v.vaultId, epoch, key);
      cr.wipe(key);
    }
    return changed;
  }

  Future<Uint8List> _openSharedSelfFirst(
    StoredVault v,
    int epoch,
    String entry,
    SharedGrantOpener? openShared,
  ) async {
    try {
      return openSharedVaultKeyEntry(
        vaultId: v.vaultId,
        epoch: epoch,
        entry: entry,
        signerIdentityPublicKey: account.identityPublicKey,
        signerPqIdentityPublicKey: account.pqIdentityPublicKey,
        recipientIdentityPublicKey: account.identityPublicKey,
        recipientPqSharingPublicKey: account.pqSharingPublicKey,
        recipientPqSharingSecretKey: account.keyset.pqSharingSecretKey,
      );
    } on LisoSecurityException {
      if (openShared == null) rethrow;
      return openShared(v, epoch, entry);
    }
  }

  void removeVault(String vaultId) {
    final m = _vaults.remove(vaultId);
    if (m == null) return;
    for (final k in m.values) {
      k.dispose();
    }
  }

  void dispose() {
    for (final m in _vaults.values) {
      for (final k in m.values) {
        k.dispose();
      }
    }
    _vaults.clear();
    account.dispose();
  }
}
