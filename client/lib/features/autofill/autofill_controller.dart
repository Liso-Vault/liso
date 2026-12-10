// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import 'autofill_bridge.dart';
import 'autofill_models.dart';

final autofillBridgeProvider = Provider<AutofillBridge>(
  (ref) => AutofillBridge(),
);

/// Short messages ("Saved Spotify to Liso") for logins imported from a native AutoFill save,
/// shown as a snack wherever the user is.
final autofillNoticesProvider = Provider<StreamController<String>>((ref) {
  final c = StreamController<String>.broadcast();
  ref.onDispose(c.close);
  return c;
});

final autofillControllerProvider =
    NotifierProvider<AutofillController, AutofillStatus>(
      AutofillController.new,
    );

/// Keeps the native OS AutoFill credential store in sync with the unlocked vault and
/// imports credentials and passkeys the native providers saved. Native saves stay queued
/// until they are in the vault (or dismissed), then are acknowledged by id.
class AutofillController extends Notifier<AutofillStatus> {
  final List<AutofillPendingSave> _pendingSaves = <AutofillPendingSave>[];

  /// Password saves being accepted or dismissed right now; a refresh must not show them again.
  final Set<String> _handling = <String>{};

  /// Imports run one at a time (unlock, vault change and app resume can overlap), so one
  /// native save is never written twice.
  Future<void> _serial = Future<void>.value();

  Future<T> _locked<T>(Future<T> Function() body) {
    final next = _serial.then((_) => body());
    _serial = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  @override
  AutofillStatus build() {
    final lisoState = ref.watch(lisoStateProvider);
    ref.watch(vaultRevisionProvider);
    if (lisoState != LisoState.unlocked) {
      _pendingSaves.clear();
    }
    unawaited(_refreshAndSync(lisoState));
    // Keep the last known platform status across rebuilds; resetting to the defaults would
    // flash "AutoFill not available" after every vault change until the refresh returns.
    final pending = List<AutofillPendingSave>.unmodifiable(_pendingSaves);
    return stateOrNull?.copyWith(pendingSaves: pending) ??
        AutofillStatus(pendingSaves: pending);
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
    // This runs unawaited from build(): a vault change can rebuild the provider meanwhile, so
    // check ref.mounted after every await. The revision notifier is taken up front so a vault
    // change made by the import still reaches the UI after such a rebuild.
    final bridge = ref.read(autofillBridgeProvider);
    final revision = ref.read(vaultRevisionProvider.notifier);
    final notices = ref.read(autofillNoticesProvider);
    final supported = await bridge.isSupported();
    if (!ref.mounted) return;
    if (!supported) {
      state = const AutofillStatus(supported: false, enabled: false);
      return;
    }
    final enabled = await bridge.isEnabled();
    if (!ref.mounted) return;
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || lisoState != LisoState.unlocked) {
      state = state.copyWith(supported: true, enabled: enabled);
      return;
    }

    final packs = ref.read(packsProvider);
    final changed = await _locked(
      () => _importPending(liso, bridge, packs, notices),
    );
    if (!ref.mounted) {
      if (changed) revision.bump();
      return;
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
    var synced = true;
    try {
      await bridge.syncCredentials(creds, passkeys: passkeys);
    } on PlatformException {
      // e.g. iOS refused the QuickType suggestions update. Still show the current status and
      // pending saves; the last successful sync time stays as it was.
      synced = false;
    }
    if (!ref.mounted) {
      if (changed) revision.bump();
      return;
    }
    state = state.copyWith(
      supported: true,
      enabled: enabled,
      credentialCount: synced ? creds.length + passkeys.length : null,
      lastSyncedAt: synced ? DateTime.now() : null,
      pendingSaves: List.unmodifiable(_pendingSaves),
    );
    if (changed) revision.bump();
  }

  /// Imports native saves without re-syncing the credential store. Runs when the app comes
  /// back to the front, e.g. right after Android's "Save to Liso" opened it.
  Future<void> importPending() async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || ref.read(lisoStateProvider) != LisoState.unlocked) {
      return;
    }
    final bridge = ref.read(autofillBridgeProvider);
    final revision = ref.read(vaultRevisionProvider.notifier);
    final packs = ref.read(packsProvider);
    final notices = ref.read(autofillNoticesProvider);
    if (!await bridge.isSupported() || !ref.mounted) return;
    final changed = await _locked(
      () => _importPending(liso, bridge, packs, notices),
    );
    if (changed) {
      revision.bump();
    } else if (ref.mounted) {
      state = state.copyWith(pendingSaves: List.unmodifiable(_pendingSaves));
    }
  }

  /// Moves every queued native save into the vault and acknowledges it. The user already said
  /// "Save" in the OS prompt, so logins are imported without asking again: a login for the same
  /// app or site and username gets its password updated instead of a duplicate. A save that
  /// fails stays queued and is listed on the AutoFill screen. Returns whether the vault changed.
  Future<bool> _importPending(
    Liso liso,
    AutofillBridge bridge,
    PackRegistry packs,
    StreamController<String> notices,
  ) async {
    final pending = await bridge.peekPendingSaves();
    var changed = false;
    final ackIds = <String>[];
    final failedPasswords = <AutofillPendingSave>[];
    final targetVault = _targetVaultId(liso);

    // 1. Passkeys first: each is acknowledged only once it is in the vault; one that fails
    //    stays queued (and usable natively) and is retried next time.
    for (final p in pending.where((p) => p.isPasskey)) {
      if ((p.rpId?.isNotEmpty ?? false) &&
          (p.credentialId?.isNotEmpty ?? false) &&
          (p.privateKey?.isNotEmpty ?? false)) {
        final alreadyExists = liso.items.list().any(
          (vi) => vi.item.fields.any(
            (f) =>
                f is ItemFieldPasskey &&
                f.value?.credentialId == p.credentialId,
          ),
        );
        if (alreadyExists) {
          if (p.id.isNotEmpty) ackIds.add(p.id);
          continue;
        }
        try {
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
          changed = true;
          if (p.id.isNotEmpty) ackIds.add(p.id);
        } on Object {
          // Left in the native queue; retried on the next refresh.
        }
      } else if (p.id.isNotEmpty) {
        ackIds.add(p.id); // malformed entry: nothing to import
      }
    }

    // 2. Passwords.
    final allowedVaults = liso.travelMode.isEnabled
        ? liso.travelMode.safeVaultIds
        : null;
    final items = [
      for (final vi in liso.items.list())
        if (allowedVaults == null || allowedVaults.contains(vi.vaultId)) vi,
    ];
    var creds = extractAutofillCredentials(items, packs);
    for (final p in pending.where((p) => !p.isPasskey)) {
      if (_handling.contains(p.id)) continue;
      if (p.password.isEmpty) {
        if (p.id.isNotEmpty) ackIds.add(p.id);
        continue;
      }
      _handling.add(p.id);
      var wrote = false;
      try {
        // "Save as New Login" (iOS save sheet) never updates the existing login.
        final existing = p.saveAsNew ? null : _findExistingLogin(creds, p);
        if (existing != null && existing.password == p.password) {
          // Already in the vault as is.
        } else if (existing != null &&
            _passwordFieldId(liso, packs, existing) != null) {
          await liso.items.setField(
            existing.vaultId,
            existing.itemId,
            _passwordFieldId(liso, packs, existing)!,
            p.password,
          );
          wrote = true;
          _notice(
            notices,
            t(
              'autofill_updated_login',
              args: {'name': _noticeName(existing.title, p)},
            ),
          );
        } else {
          await _createLogin(liso, p);
          wrote = true;
          _notice(
            notices,
            t('autofill_saved_login', args: {'name': _noticeName(null, p)}),
          );
        }
        if (p.id.isNotEmpty) ackIds.add(p.id);
        if (wrote) {
          changed = true;
          // A second save for the same login in this batch must see the first one.
          creds = extractAutofillCredentials([
            for (final vi in liso.items.list())
              if (allowedVaults == null || allowedVaults.contains(vi.vaultId))
                vi,
          ], packs);
        }
      } on Object {
        failedPasswords.add(p);
      } finally {
        _handling.remove(p.id);
      }
    }
    await bridge.ackPendingSaves(ackIds);
    _pendingSaves
      ..clear()
      ..addAll(failedPasswords);
    return changed;
  }

  static void _notice(StreamController<String> notices, String message) {
    try {
      notices.add(message);
    } on Object {
      // no listener (tests) or closed: the vault write already happened
    }
  }

  static String _noticeName(String? existingTitle, AutofillPendingSave p) {
    for (final s in [
      existingTitle,
      p.title,
      p.domain,
      p.packageName,
      p.username,
    ]) {
      if (s != null && s.trim().isNotEmpty) return s.trim();
    }
    return 'Liso';
  }

  /// The login this save replaces: same username on exactly the same website, or, for a save
  /// with no website, the same app. Deliberately strict because the password is overwritten
  /// without asking: no related subdomains, and never the app package of a website save (that
  /// is the browser, shared by every site).
  static AutofillCredential? _findExistingLogin(
    List<AutofillCredential> creds,
    AutofillPendingSave p,
  ) {
    if (!p.domainVerified) return null;
    final domain = _webDomain(p);
    final pkg = _appPackage(p);
    if (domain == null && pkg == null) return null;
    final user = p.username.trim().toLowerCase();
    for (final c in creds) {
      if (c.username.trim().toLowerCase() != user) continue;
      if (domain != null
          ? c.domains.contains(domain)
          : c.packageNames.contains(pkg)) {
        return c;
      }
    }
    return null;
  }

  static String? _webDomain(AutofillPendingSave p) {
    final d = p.domain?.trim() ?? '';
    return d.isEmpty ? null : normalizeAutofillDomain(d);
  }

  /// The app a save belongs to; null for website saves, where the package is the browser.
  static String? _appPackage(AutofillPendingSave p) {
    final pkg = p.packageName?.trim() ?? '';
    return pkg.isEmpty || _webDomain(p) != null ? null : pkg;
  }

  /// The id of the field that holds [c]'s password (same rules as [extractAutofillCredentials]).
  static String? _passwordFieldId(
    Liso liso,
    PackRegistry packs,
    AutofillCredential c,
  ) {
    final item = liso.items.get(c.vaultId, c.itemId);
    if (item == null) return null;
    final template = packs.template(item.template.templateId);
    final roleByKey = <String, String>{
      if (template != null)
        for (final tf in template.fields)
          if (tf.key != null && tf.autofill != null) tf.key!: tf.autofill!,
    };
    for (final f in item.fields) {
      final json = f.toJson();
      final id = json['id'] as String? ?? '';
      final type = json['type'] as String? ?? '';
      if (json['value'] is! String?) continue;
      if (roleByKey[id] == 'password' ||
          type == 'password' ||
          id == 'password') {
        return id;
      }
    }
    return null;
  }

  Future<void> _createLogin(Liso liso, AutofillPendingSave pending) async {
    final urls = <ItemUrl>[
      if (pending.domain != null && pending.domain!.isNotEmpty)
        ItemUrl(url: 'https://${pending.domain}', match: UrlMatch.domain),
      if (_appPackage(pending) != null)
        ItemUrl(url: appIdUrl(_appPackage(pending)!), match: UrlMatch.exact),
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
    // Take the entry out first so a second tap cannot save it again or remove a different
    // entry that slid into this index; it goes back if the save fails.
    final pending = _pendingSaves.removeAt(index);
    state = state.copyWith(pendingSaves: List.unmodifiable(_pendingSaves));
    _handling.add(pending.id);
    try {
      await _createLogin(liso, pending);
    } on Object {
      _handling.remove(pending.id);
      _pendingSaves.insert(index.clamp(0, _pendingSaves.length), pending);
      state = state.copyWith(pendingSaves: List.unmodifiable(_pendingSaves));
      rethrow;
    }
    try {
      await ref.read(autofillBridgeProvider).ackPendingSaves([pending.id]);
    } finally {
      _handling.remove(pending.id);
    }
    ref.read(vaultRevisionProvider.notifier).bump();
  }

  Future<void> dismissPendingSave(int index) async {
    if (index < 0 || index >= _pendingSaves.length) return;
    final pending = _pendingSaves.removeAt(index);
    state = state.copyWith(pendingSaves: List.unmodifiable(_pendingSaves));
    _handling.add(pending.id);
    try {
      await ref.read(autofillBridgeProvider).ackPendingSaves([pending.id]);
    } finally {
      _handling.remove(pending.id);
    }
  }
}
