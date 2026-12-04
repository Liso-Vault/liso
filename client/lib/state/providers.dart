// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../app/config.dart';
import '../core/prefs.dart';
import '../core/secure_platform.dart';

/// Opens a [Liso] for [serverUrl] (null = local-only). The app opens the sqlite store and the
/// platform key store; tests pass an in-memory store and cheap Argon2 parameters.
typedef LisoOpener = Future<Liso> Function(Uri? serverUrl);

final appConfigProvider = Provider<AppConfig>(
  (ref) => AppConfig.fromEnvironment(),
);

/// Overridden in `main()` (and in tests) once shared_preferences is loaded.
final prefsProvider = Provider<AppPrefs>(
  (ref) => throw UnimplementedError('prefsProvider'),
);

/// The loaded content packs (overridden in `main()` and tests).
final packsProvider = Provider<PackRegistry>(
  (ref) => throw UnimplementedError('packsProvider'),
);

final lisoOpenerProvider = Provider<LisoOpener>(
  (ref) => throw UnimplementedError('lisoOpenerProvider'),
);

/// Server URL for a mode (an existing account keeps the server it was created with).
Uri? serverUrlFor(ServerMode mode, AppConfig config, AppPrefs prefs) =>
    switch (mode) {
      ServerMode.cloud => Uri.parse(config.apiUrl),
      ServerMode.selfHosted =>
        prefs.selfHostedUrl.isEmpty
            ? null
            : Uri.parse(prefs.selfHostedUrl.trim()),
      ServerMode.localOnly => null,
    };

/// Owns the single [Liso] engine of this app.
class LisoController extends AsyncNotifier<Liso> {
  Liso? _liso;

  @override
  Future<Liso> build() async {
    ref.onDispose(() {
      final l = _liso;
      _liso = null;
      if (l != null) unawaited(l.close());
    });
    final prefs = ref.read(prefsProvider);
    final url = serverUrlFor(
      prefs.serverMode,
      ref.read(appConfigProvider),
      prefs,
    );
    try {
      return _liso = await ref.read(lisoOpenerProvider)(url);
    } on LisoLegacyDataClearedException {
      // Liso.open already wiped the leftover Liso 2.0 data; reopen cleanly and show a notice
      // on the welcome screen instead of crashing.
      ref.read(legacyDataClearedProvider.notifier).markCleared();
      return _liso = await ref.read(lisoOpenerProvider)(url);
    }
  }

  /// Switches the server mode before an account exists (onboarding). Reopens the engine on
  /// the same store, which holds no account yet.
  Future<Liso> setServerMode(ServerMode mode, {String? selfHostedUrl}) async {
    final prefs = ref.read(prefsProvider);
    final current = _liso;
    if (current != null && current.hasAccount) {
      throw const LisoStateException(
        'the server cannot change while an account exists',
      );
    }
    prefs.serverMode = mode;
    if (selfHostedUrl != null) prefs.selfHostedUrl = selfHostedUrl;
    final url = serverUrlFor(mode, ref.read(appConfigProvider), prefs);
    _liso = null;
    if (current != null) await current.close();
    final next = await ref.read(lisoOpenerProvider)(url);
    _liso = next;
    state = AsyncData(next);
    return next;
  }
}

final lisoProvider = AsyncNotifierProvider<LisoController, Liso>(
  LisoController.new,
);

/// The engine once opened (null while loading).
final lisoOrNullProvider = Provider<Liso?>(
  (ref) => ref.watch(lisoProvider).value,
);

/// [LisoState] that follows the engine's state stream.
final lisoStateProvider = NotifierProvider<LisoStateNotifier, LisoState?>(
  LisoStateNotifier.new,
);

class LisoStateNotifier extends Notifier<LisoState?> {
  @override
  LisoState? build() {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null) return null;
    final sub = liso.stateChanges.listen((s) => state = s);
    ref.onDispose(sub.cancel);
    return liso.state;
  }
}

/// Bumps after record and vault changes (local writes and sync), debounced, so derived lists
/// rebuild. Read it with `ref.watch` in any provider that reads the vault.
final vaultRevisionProvider = NotifierProvider<VaultRevision, int>(
  VaultRevision.new,
);

class VaultRevision extends Notifier<int> {
  @override
  int build() {
    final liso = ref.watch(lisoOrNullProvider);
    ref.watch(lisoStateProvider);
    if (liso == null) return 0;
    Timer? debounce;
    final sub = liso.changes.listen((_) {
      debounce?.cancel();
      debounce = Timer(const Duration(milliseconds: 40), bump);
    });
    ref.onDispose(() {
      debounce?.cancel();
      unawaited(sub.cancel());
    });
    return 0;
  }

  void bump() => state = state + 1;
}

/// Realtime socket status and the latest notable sync event.
class SyncStatus {
  const SyncStatus({
    this.socket = AccountSocketStatus.disconnected,
    this.lastEvent,
  });
  final AccountSocketStatus socket;
  final SyncEvent? lastEvent;
}

final syncStatusProvider = NotifierProvider<SyncStatusNotifier, SyncStatus>(
  SyncStatusNotifier.new,
);

class SyncStatusNotifier extends Notifier<SyncStatus> {
  @override
  SyncStatus build() {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null) return const SyncStatus();
    final sub = liso.syncEvents.listen((e) {
      state = switch (e) {
        SyncSocketStatusChanged(:final status) => SyncStatus(
          socket: status,
          lastEvent: e,
        ),
        _ => SyncStatus(socket: state.socket, lastEvent: e),
      };
    });
    ref.onDispose(sub.cancel);
    // Built after the socket may already be up: start from its current status.
    return SyncStatus(
      socket: liso.sync?.socket?.status ?? AccountSocketStatus.disconnected,
    );
  }
}

/// Audit C6d (owner decision D3: warn, don't refuse). Shared vaults whose new key epoch was
/// opened with an owner/admin identity this user never verified, as vault id -> signer account
/// ids. The SDK reports each epoch once ([SyncUnverifiedEpochSigner]; the opened key is then
/// cached), so the warnings are kept in prefs until the signer is verified. Kept alive from
/// the app root so no event is missed during unlock.
final unverifiedSignersProvider =
    NotifierProvider<UnverifiedSignersNotifier, Map<String, Set<String>>>(
      UnverifiedSignersNotifier.new,
    );

class UnverifiedSignersNotifier extends Notifier<Map<String, Set<String>>> {
  @override
  Map<String, Set<String>> build() {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso != null) {
      final sub = liso.syncEvents.listen((e) {
        if (e is SyncUnverifiedEpochSigner) {
          record(e.vaultId, e.signerAccountId);
        }
      });
      ref.onDispose(sub.cancel);
    }
    final out = <String, Set<String>>{};
    for (final entry in ref.read(prefsProvider).unverifiedEpochSigners) {
      final parts = entry.split(' ');
      if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) continue;
      (out[parts[0]] ??= <String>{}).add(parts[1]);
    }
    return out;
  }

  /// [signerAccountId]'s unverified key opened a new key epoch of [vaultId].
  void record(String vaultId, String signerAccountId) {
    if (state[vaultId]?.contains(signerAccountId) ?? false) return;
    _set({
      ...state,
      vaultId: {...?state[vaultId], signerAccountId},
    });
  }

  /// The user verified [signerAccountId]'s Safety Number: clear its warnings in every vault.
  void resolveSigner(String signerAccountId) {
    if (!state.values.any((s) => s.contains(signerAccountId))) return;
    _set({
      for (final e in state.entries)
        if (e.value.difference({signerAccountId}) case final rest
            when rest.isNotEmpty)
          e.key: rest,
    });
  }

  void _set(Map<String, Set<String>> next) {
    state = next;
    ref.read(prefsProvider).unverifiedEpochSigners = [
      for (final e in next.entries)
        for (final s in e.value) '${e.key} $s',
    ]..sort();
  }
}

/// Clipboard with the user's auto-clear setting.
final clipboardProvider = Provider<SecureClipboard>((ref) {
  final c = SecureClipboard(
    seconds: ref.read(prefsProvider).clipboardClearSeconds,
  );
  ref.onDispose(c.dispose);
  return c;
});

/// Whether the current onboarding flow is upgrading from a Liso 1.x vault.
enum OnboardingLegacyMode {
  /// Standard new-vault creation.
  none,

  /// Upgrading an installed Liso 1.x vault found on this device (PLAN §8.3 path 1).
  inPlace,

  /// Migrating from Liso v1 Cloud or a `.liso`/`.json` backup file (PLAN §8.3 paths 2 & 3).
  cloudOrFile,
}

/// Pending recovery phrase while the create-account flow shows and confirms it. Cleared when
/// the flow ends (Dart strings cannot be zeroed; it is dropped as soon as possible).
class OnboardingState {
  const OnboardingState({
    this.phrase,
    this.inProgress = false,
    this.legacyMode = OnboardingLegacyMode.none,
    this.v1PhraseHint,
  });
  final String? phrase;
  final bool inProgress;
  final OnboardingLegacyMode legacyMode;

  /// Optional v1 recovery phrase carried over from `RestoreScreen` so the user does not have
  /// to re-type it in Step 6. Cleared in [OnboardingController.finish].
  final String? v1PhraseHint;

  bool get isMigrating => legacyMode != OnboardingLegacyMode.none;
  int get totalSteps => isMigrating ? 6 : 5;
}

final onboardingProvider =
    NotifierProvider<OnboardingController, OnboardingState>(
      OnboardingController.new,
    );

class OnboardingController extends Notifier<OnboardingState> {
  @override
  OnboardingState build() => const OnboardingState();

  /// Selects a v1 upgrade flow before entering Server Mode (keeps [inProgress] false until the
  /// account is created).
  void startMigration(OnboardingLegacyMode mode, {String? v1PhraseHint}) =>
      state = OnboardingState(legacyMode: mode, v1PhraseHint: v1PhraseHint);

  /// Resets any pending v1 upgrade choice for a fresh vault creation.
  void clearMigration() => state = const OnboardingState();

  void begin() => state = OnboardingState(
    inProgress: true,
    legacyMode: state.legacyMode,
    v1PhraseHint: state.v1PhraseHint,
  );

  void setPhrase(String phrase) => state = OnboardingState(
    phrase: phrase,
    inProgress: true,
    legacyMode: state.legacyMode,
    v1PhraseHint: state.v1PhraseHint,
  );

  void finish() => state = const OnboardingState();
}

/// Set to true when Liso 2.1 cleared leftover pre-post-quantum Liso 2.0 data on this device so
/// the welcome screen can explain what happened instead of crashing.
final legacyDataClearedProvider =
    NotifierProvider<LegacyDataClearedNotifier, bool>(
      LegacyDataClearedNotifier.new,
    );

class LegacyDataClearedNotifier extends Notifier<bool> {
  @override
  bool build() => false;
  void markCleared() => state = true;
  void dismiss() => state = false;
}

/// Bumped whenever v1 migration prefs (`legacyInPlaceImported`, `legacyPromptDismissed`,
/// `legacyMigrationDone`) change so banners and screens rebuild immediately.
final legacyPromptRevisionProvider =
    NotifierProvider<LegacyPromptRevision, int>(LegacyPromptRevision.new);

class LegacyPromptRevision extends Notifier<int> {
  @override
  int build() => 0;
  void bump() => state++;
}

/// Settings that change at runtime and rebuild the UI (theme, brightness).
class UiSettings {
  const UiSettings({required this.themeId, required this.brightness});
  final String themeId;
  final String brightness;
}

final uiSettingsProvider = NotifierProvider<UiSettingsNotifier, UiSettings>(
  UiSettingsNotifier.new,
);

class UiSettingsNotifier extends Notifier<UiSettings> {
  @override
  UiSettings build() {
    final p = ref.read(prefsProvider);
    return UiSettings(themeId: p.themeId, brightness: p.brightness);
  }

  void setTheme(String id) {
    ref.read(prefsProvider).themeId = id;
    state = UiSettings(themeId: id, brightness: state.brightness);
  }

  void setBrightness(String b) {
    ref.read(prefsProvider).brightness = b;
    state = UiSettings(themeId: state.themeId, brightness: b);
  }
}
