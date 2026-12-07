// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../app/config.dart';
import '../core/prefs.dart';
import '../core/secure_platform.dart';
import '../ui/favicon_service.dart';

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

/// The saved [ServerMode], for widgets to watch. [AppPrefs] is not reactive, and a finished
/// move changes the mode while the same unlocked engine keeps running, so screens that branch
/// on the mode (Liso Cloud rows, billing) watch this instead of reading the prefs. Every
/// write to `prefs.serverMode` invalidates it.
final serverModeProvider = Provider<ServerMode>(
  (ref) => ref.watch(prefsProvider).serverMode,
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

  /// Records the server an existing account now uses after it moved (the engine already
  /// switched itself, staying unlocked), so the next launch opens the same mode.
  void adoptServer(ServerMode mode, {String? selfHostedUrl}) {
    final prefs = ref.read(prefsProvider);
    prefs.serverMode = mode;
    if (selfHostedUrl != null) prefs.selfHostedUrl = selfHostedUrl;
    ref.invalidate(serverModeProvider);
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
    final prevMode = prefs.serverMode;
    final prevSelfHosted = prefs.selfHostedUrl;
    prefs.serverMode = mode;
    if (selfHostedUrl != null) prefs.selfHostedUrl = selfHostedUrl;
    ref.invalidate(serverModeProvider);
    final url = serverUrlFor(mode, ref.read(appConfigProvider), prefs);
    _liso = null;
    if (current != null) await current.close();
    try {
      final next = await ref.read(lisoOpenerProvider)(url);
      _liso = next;
      state = AsyncData(next);
      return next;
    } on Object catch (e, st) {
      // Don't leave the closed engine in state or prefs naming a mode that never opened:
      // restore the previous mode and reopen it.
      prefs.serverMode = prevMode;
      prefs.selfHostedUrl = prevSelfHosted;
      ref.invalidate(serverModeProvider);
      try {
        final back = await ref.read(lisoOpenerProvider)(
          serverUrlFor(prevMode, ref.read(appConfigProvider), prefs),
        );
        _liso = back;
        state = AsyncData(back);
      } on Object catch (e2, st2) {
        state = AsyncError(e2, st2);
      }
      Error.throwWithStackTrace(e, st);
    }
  }
}

final lisoProvider = AsyncNotifierProvider<LisoController, Liso>(
  LisoController.new,
);

/// The engine once opened (null while loading).
final lisoOrNullProvider = Provider<Liso?>(
  (ref) => ref.watch(lisoProvider).value,
);

/// Whether the vault has locked during this app session (auto-lock or manual lock), as
/// opposed to starting locked on a cold launch. When true, the unlock screen stays on the
/// locked state and waits for the user to initiate unlock instead of popping up an OS
/// biometric, screen-lock or passkey prompt automatically.
final lockedInSessionProvider =
    NotifierProvider<LockedInSessionNotifier, bool>(
      LockedInSessionNotifier.new,
    );

class LockedInSessionNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void markLocked() => state = true;
}

/// [LisoState] that follows the engine's state stream.
final lisoStateProvider = NotifierProvider<LisoStateNotifier, LisoState?>(
  LisoStateNotifier.new,
);

class LisoStateNotifier extends Notifier<LisoState?> {
  @override
  LisoState? build() {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null) return null;
    final sub = liso.stateChanges.listen((s) {
      if (state == LisoState.unlocked && s == LisoState.locked) {
        ref.read(lockedInSessionProvider.notifier).markLocked();
      }
      state = s;
    });
    ref.onDispose(sub.cancel);
    return liso.state;
  }
}

/// Bumps after record and vault changes (local writes and sync), debounced, so derived lists
/// rebuild. Read it with `ref.watch` in any provider that reads the vault.
/// Bumped when the auto-lock preferences change so `SecurityLayer` re-arms its idle timer at
/// once instead of on the next tap.
final lockPrefsRevisionProvider = NotifierProvider<LockPrefsRevision, int>(
  LockPrefsRevision.new,
);

class LockPrefsRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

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
    // Rebuild on lock/unlock: the socket's final `closed` event is lost in teardown, so a
    // locked app would otherwise keep showing "connected".
    final lisoState = ref.watch(lisoStateProvider);
    if (liso == null || lisoState != LisoState.unlocked) {
      return const SyncStatus();
    }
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

/// A sync the user started (a Sync Now button) is running. Every sync button watches it, so
/// a tap anywhere spins them all and a second tap while it runs does nothing.
final manualSyncProvider = NotifierProvider<ManualSyncNotifier, bool>(
  ManualSyncNotifier.new,
);

class ManualSyncNotifier extends Notifier<bool> {
  /// A sync this short still shows the spinner this long, so the tap visibly did something.
  static const minVisible = Duration(milliseconds: 600);

  @override
  bool build() => false;

  /// Runs [sync] unless one is already running; errors pass through to the caller.
  Future<void> run(Future<void> Function() sync) async {
    if (state) return;
    state = true;
    final watch = Stopwatch()..start();
    try {
      await sync();
    } finally {
      final left = minVisible - watch.elapsed;
      if (left > Duration.zero) await Future<void>.delayed(left);
      state = false;
    }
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
    this.resumeLocation,
    this.legacyMode = OnboardingLegacyMode.none,
    this.v1PhraseHint,
  });
  final String? phrase;
  final bool inProgress;

  /// Onboarding route to return to if the vault locks mid-onboarding (e.g. backgrounding on
  /// mobile while confirming the recovery phrase) and the user unlocks again.
  final String? resumeLocation;
  final OnboardingLegacyMode legacyMode;

  /// Optional v1 recovery phrase carried over from `RestoreScreen` so the user does not have
  /// to re-type it in Step 6. Cleared in [OnboardingController.finish].
  final String? v1PhraseHint;

  bool get isMigrating => legacyMode != OnboardingLegacyMode.none;
  int get totalSteps => isMigrating ? 3 : 2;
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

  /// Clears [inProgress] after a cancelled or failed creation attempt while preserving any
  /// selected v1 migration mode so the user can retry or navigate back cleanly.
  void abortAttempt() => state = OnboardingState(
    inProgress: false,
    legacyMode: state.legacyMode,
    v1PhraseHint: state.v1PhraseHint,
  );

  void setPhrase(String phrase, {String? resumeLocation}) =>
      state = OnboardingState(
        phrase: phrase,
        inProgress: true,
        resumeLocation: resumeLocation ?? state.resumeLocation,
        legacyMode: state.legacyMode,
        v1PhraseHint: state.v1PhraseHint,
      );

  void setResumeLocation(String location) => state = OnboardingState(
    phrase: state.phrase,
    inProgress: state.inProgress,
    resumeLocation: location,
    legacyMode: state.legacyMode,
    v1PhraseHint: state.v1PhraseHint,
  );

  void finish() => state = const OnboardingState();
}

/// In-memory recovery phrase from the current unlocked creation session so a user who
/// deferred backup can view and confirm it immediately without rotating the recovery slot.
/// Cleared automatically whenever the vault locks or signs out, or once confirmed.
final sessionBackupPhraseProvider =
    NotifierProvider<SessionBackupPhraseNotifier, String?>(
      SessionBackupPhraseNotifier.new,
    );

class SessionBackupPhraseNotifier extends Notifier<String?> {
  @override
  String? build() {
    ref.listen(lisoStateProvider, (_, next) {
      if (next != LisoState.unlocked) state = null;
    });
    return null;
  }

  void set(String phrase) => state = phrase;
  void clear() => state = null;
}

/// True when the user dismissed the optional "Add a Master Password" banner on this account.
final masterPasswordPromptDismissedProvider =
    NotifierProvider<MasterPasswordPromptDismissedNotifier, bool>(
      MasterPasswordPromptDismissedNotifier.new,
    );

class MasterPasswordPromptDismissedNotifier extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(lisoStateProvider);
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || !liso.hasAccount) return false;
    final id = liso.lisoId;
    return id.isNotEmpty &&
        ref.read(prefsProvider).masterPasswordPromptDismissedFor(id);
  }

  void dismiss() {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || !liso.hasAccount) return;
    final id = liso.lisoId;
    if (id.isEmpty) return;
    ref.read(prefsProvider).setMasterPasswordPromptDismissed(id, true);
    state = true;
  }
}

/// True while this vault's recovery phrase has not yet been backed up and confirmed.
/// Persisted per Liso ID; cleared once the user completes the backup confirmation flow.
final phraseUnconfirmedProvider =
    NotifierProvider<PhraseUnconfirmedNotifier, bool>(
      PhraseUnconfirmedNotifier.new,
    );

class PhraseUnconfirmedNotifier extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(lisoStateProvider);
    final id = _lisoId;
    return id != null && ref.read(prefsProvider).phraseUnconfirmedFor(id);
  }

  String? get _lisoId {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || !liso.hasAccount) return null;
    final id = liso.lisoId;
    return id.isEmpty ? null : id;
  }

  void _set(bool pending) {
    final id = _lisoId;
    if (id == null) return;
    ref.read(prefsProvider).setPhraseUnconfirmed(id, pending);
    state = pending;
  }

  /// Right after the account is created, before the phrase is backed up.
  void markPending() => _set(true);

  /// The phrase was backed up and confirmed, or replaced by a new one the user saw.
  void confirm() {
    _set(false);
    ref.read(sessionBackupPhraseProvider.notifier).clear();
  }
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

/// Settings that change at runtime and rebuild the UI (theme, brightness, website icons).
class UiSettings {
  const UiSettings({
    required this.themeId,
    required this.brightness,
    this.showWebsiteIcons = false,
  });
  final String themeId;
  final String brightness;
  final bool showWebsiteIcons;
}

final uiSettingsProvider = NotifierProvider<UiSettingsNotifier, UiSettings>(
  UiSettingsNotifier.new,
);

class UiSettingsNotifier extends Notifier<UiSettings> {
  @override
  UiSettings build() {
    final p = ref.read(prefsProvider);
    return UiSettings(
      themeId: p.themeId,
      brightness: p.brightness,
      showWebsiteIcons: p.showWebsiteIcons,
    );
  }

  void setTheme(String id) {
    ref.read(prefsProvider).themeId = id;
    state = UiSettings(
      themeId: id,
      brightness: state.brightness,
      showWebsiteIcons: state.showWebsiteIcons,
    );
  }

  void setBrightness(String b) {
    ref.read(prefsProvider).brightness = b;
    state = UiSettings(
      themeId: state.themeId,
      brightness: b,
      showWebsiteIcons: state.showWebsiteIcons,
    );
  }

  void setShowWebsiteIcons(bool enabled) {
    ref.read(prefsProvider).showWebsiteIcons = enabled;
    if (!enabled) {
      unawaited(FaviconService.instance.clearCache());
    }
    state = UiSettings(
      themeId: state.themeId,
      brightness: state.brightness,
      showWebsiteIcons: enabled,
    );
  }
}
