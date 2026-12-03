// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../../state/providers.dart';
import 'autofill_bridge.dart';
import 'autofill_models.dart';

final autofillBridgeProvider = Provider<AutofillBridge>(
  (ref) => AutofillBridge(),
);

final autofillControllerProvider =
    NotifierProvider<AutofillController, AutofillStatus>(
      AutofillController.new,
    );

/// Keeps the native OS AutoFill credential store in sync with the unlocked vault and
/// drains any credentials saved from Android's `onSaveRequest`.
class AutofillController extends Notifier<AutofillStatus> {
  final List<AutofillPendingSave> _pendingSaves = <AutofillPendingSave>[];

  @override
  AutofillStatus build() {
    final lisoState = ref.watch(lisoStateProvider);
    ref.watch(vaultRevisionProvider);
    if (lisoState != LisoState.unlocked) {
      _pendingSaves.clear();
    }
    unawaited(_refreshAndSync(lisoState));
    return AutofillStatus(pendingSaves: List.unmodifiable(_pendingSaves));
  }

  String _targetVaultId(Liso liso) {
    if (!liso.travelMode.isEnabled) return liso.personalVaultId;
    if (liso.travelMode.isVaultSafe(liso.personalVaultId)) {
      return liso.personalVaultId;
    }
    final visible = liso.travelMode.visibleVaultIds();
    return visible.isNotEmpty ? visible.first : liso.personalVaultId;
  }

  Future<void> _refreshAndSync(LisoState? lisoState) async {
    final bridge = ref.read(autofillBridgeProvider);
    final supported = await bridge.isSupported();
    if (!supported) {
      state = const AutofillStatus(supported: false, enabled: false);
      return;
    }
    final enabled = await bridge.isEnabled();
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || lisoState != LisoState.unlocked) {
      state = state.copyWith(supported: true, enabled: enabled);
      return;
    }

    final packs = ref.read(packsProvider);
    // 1. Consume pending native saves FIRST so newly registered OS passkeys are persisted into
    //    the vault before syncCredentials replaces the native cache.
    final pending = await bridge.consumePendingSaves();
    var savedAnyPasskey = false;
    final targetVault = _targetVaultId(liso);
    for (final p in pending) {
      if (p.isPasskey &&
          (p.rpId?.isNotEmpty ?? false) &&
          (p.credentialId?.isNotEmpty ?? false) &&
          (p.privateKey?.isNotEmpty ?? false)) {
        final alreadyExists = liso.items.list().any(
          (vi) => vi.item.fields.any(
            (f) => f is ItemFieldPasskey && f.value?.credentialId == p.credentialId,
          ),
        );
        if (!alreadyExists) {
          final rpId = p.rpId!.toLowerCase();
          final pkValue = PasskeyValue(
            credentialId: p.credentialId!,
            rpId: rpId,
            rpName: p.rpName,
            userHandle: p.userHandle ?? '',
            userName: p.username,
            userDisplayName: p.userDisplayName,
            privateKey: p.privateKey!,
            algorithm: p.algorithm,
            discoverable: true,
            signCount: p.signCount,
            createdAt: p.createdAtMs > 0 ? p.createdAtMs : liso.clock.nowMs(),
          );
          await liso.items.create(
            vaultId: targetVault,
            templateId: 'liso.passkey',
            title: p.title.isNotEmpty ? p.title : (p.rpName ?? rpId),
            values: {
              'rp_id': rpId,
              if (p.username.isNotEmpty) 'username': p.username,
              if ((p.userHandle ?? '').isNotEmpty) 'user_handle': p.userHandle!,
              'credential_id': p.credentialId!,
              'passkey': pkValue.toJson(),
            },
            urls: [ItemUrl(url: 'https://$rpId', match: UrlMatch.domain)],
          );
          savedAnyPasskey = true;
        }
      } else {
        _pendingSaves.add(p);
      }
    }

    // 2. Respect Travel Mode: only sync credentials & passkeys from travel-safe vaults when ON.
    final allowedVaults = liso.travelMode.isEnabled
        ? liso.travelMode.safeVaultIds
        : null;
    final items = [
      for (final vi in liso.items.list())
        if (allowedVaults == null || allowedVaults.contains(vi.vaultId)) vi,
    ];
    final creds = extractAutofillCredentials(items, packs);
    final passkeys = extractAutofillPasskeys(items);
    await bridge.syncCredentials(creds, passkeys: passkeys);
    state = state.copyWith(
      supported: true,
      enabled: enabled,
      credentialCount: creds.length + passkeys.length,
      lastSyncedAt: DateTime.now(),
      pendingSaves: List.unmodifiable(_pendingSaves),
    );
    if (savedAnyPasskey) {
      ref.read(vaultRevisionProvider.notifier).bump();
    }
  }

  /// Re-checks OS AutoFill enabled status and re-syncs credentials if unlocked.
  Future<void> refresh() => _refreshAndSync(ref.read(lisoStateProvider));

  /// Opens the platform AutoFill settings picker.
  Future<bool> openSystemSettings() async {
    final opened = await ref.read(autofillBridgeProvider).openSettings();
    await refresh();
    return opened;
  }

  /// Wipes all cached credentials from the native AutoFill store.
  Future<void> clearCache() async {
    await ref.read(autofillBridgeProvider).clearCredentials();
    state = state.copyWith(credentialCount: 0, clearLastSyncedAt: true);
  }

  /// Saves a pending Android `onSaveRequest` login into the active vault.
  Future<void> acceptPendingSave(int index) async {
    if (index < 0 || index >= _pendingSaves.length) return;
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return;
    final pending = _pendingSaves[index];
    final urls = <ItemUrl>[
      if (pending.domain != null && pending.domain!.isNotEmpty)
        ItemUrl(url: 'https://${pending.domain}', match: UrlMatch.domain),
      if (pending.packageName != null && pending.packageName!.isNotEmpty)
        ItemUrl(
          url: 'androidapp://${pending.packageName}',
          match: UrlMatch.exact,
        ),
    ];
    await liso.items.create(
      vaultId: _targetVaultId(liso),
      templateId: 'liso.login',
      title: pending.title.isEmpty
          ? (pending.domain ?? pending.username)
          : pending.title,
      values: {
        'username': pending.username,
        'password': pending.password,
        if (pending.domain != null && pending.domain!.isNotEmpty)
          'website': 'https://${pending.domain}',
      },
      urls: urls,
    );
    _pendingSaves.removeAt(index);
    state = state.copyWith(pendingSaves: List.unmodifiable(_pendingSaves));
    ref.read(vaultRevisionProvider.notifier).bump();
  }

  void dismissPendingSave(int index) {
    if (index < 0 || index >= _pendingSaves.length) return;
    _pendingSaves.removeAt(index);
    state = state.copyWith(pendingSaves: List.unmodifiable(_pendingSaves));
  }
}
