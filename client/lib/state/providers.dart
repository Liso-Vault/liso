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
    return _liso = await ref.read(lisoOpenerProvider)(url);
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

/// Clipboard with the user's auto-clear setting.
final clipboardProvider = Provider<SecureClipboard>((ref) {
  final c = SecureClipboard(
    seconds: ref.read(prefsProvider).clipboardClearSeconds,
  );
  ref.onDispose(c.dispose);
  return c;
});

/// Pending recovery phrase while the create-account flow shows and confirms it. Cleared when
/// the flow ends (Dart strings cannot be zeroed; it is dropped as soon as possible).
class OnboardingState {
  const OnboardingState({this.phrase, this.inProgress = false});
  final String? phrase;
  final bool inProgress;
}

final onboardingProvider =
    NotifierProvider<OnboardingController, OnboardingState>(
      OnboardingController.new,
    );

class OnboardingController extends Notifier<OnboardingState> {
  @override
  OnboardingState build() => const OnboardingState();

  void begin() => state = const OnboardingState(inProgress: true);
  void setPhrase(String phrase) =>
      state = OnboardingState(phrase: phrase, inProgress: true);
  void finish() => state = const OnboardingState();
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
