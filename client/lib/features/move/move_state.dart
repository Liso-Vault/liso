// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:liso_sdk/liso_sdk.dart';

import '../../app/config.dart';
import '../../core/prefs.dart';
import '../../state/providers.dart';

/// Normalized Liso Cloud base URL of this build.
String cloudUrlOf(AppConfig config) =>
    ApiClient(serverUrl: Uri.parse(config.apiUrl)).serverUrl.toString();

/// Whether this account can move to Liso Cloud from here: it isn't on Liso Cloud already,
/// and on the web only the official origin can reach it (Liso Cloud's CORS allow-list).
bool canMoveToCloud(AppConfig config, Liso? liso) {
  if (liso == null || !liso.isUnlocked || config.apiUrl.isEmpty) return false;
  if (liso.account?.serverUrl == cloudUrlOf(config)) return false;
  return true;
}

/// On the web, only app.lisovault.com may talk to Liso Cloud.
bool get moveBlockedOnThisWebOrigin =>
    kIsWeb &&
    Uri.base.host != 'app.lisovault.com' &&
    Uri.base.host != 'localhost';

/// Host name to show for a server URL.
String hostOf(String? url) =>
    url == null ? '' : (Uri.tryParse(url)?.host ?? url);

/// Plan limits on Liso Cloud before sign-in (`GET /cloud/v1/plans`). Null limit = unlimited.
class CloudPlanLimits {
  const CloudPlanLimits({
    required this.premium,
    this.maxVaults,
    this.storageBytes,
    this.maxUploadBytes,
  });

  factory CloudPlanLimits.fromJson(Map<String, Object?> j) => CloudPlanLimits(
    premium: j['premium'] == true,
    maxVaults: (j['max_vaults'] as num?)?.toInt(),
    storageBytes: (j['storage_bytes'] as num?)?.toInt(),
    maxUploadBytes: (j['max_upload_bytes'] as num?)?.toInt(),
  );

  final bool premium;
  final int? maxVaults;
  final int? storageBytes;
  final int? maxUploadBytes;
}

class CloudPlans {
  const CloudPlans({
    required this.trialDays,
    required this.free,
    required this.trial,
  });

  /// Used when the endpoint can't be reached (the documented defaults).
  static const fallback = CloudPlans(
    trialDays: 14,
    free: CloudPlanLimits(
      premium: false,
      maxVaults: 2,
      storageBytes: 0,
      maxUploadBytes: 0,
    ),
    trial: CloudPlanLimits(
      premium: true,
      maxVaults: 100,
      storageBytes: 10 * 1024 * 1024 * 1024,
      maxUploadBytes: 2 * 1024 * 1024 * 1024,
    ),
  );

  factory CloudPlans.fromJson(Map<String, Object?> j) {
    final plans = j['plans']! as Map<String, Object?>;
    return CloudPlans(
      trialDays: (j['trial_days'] as num?)?.toInt() ?? 14,
      free: CloudPlanLimits.fromJson(plans['free']! as Map<String, Object?>),
      trial: CloudPlanLimits.fromJson(plans['trial']! as Map<String, Object?>),
    );
  }

  final int trialDays;
  final CloudPlanLimits free;
  final CloudPlanLimits trial;
}

final cloudPlansProvider = FutureProvider<CloudPlans>((ref) async {
  final config = ref.read(appConfigProvider);
  try {
    final r = await http
        .get(Uri.parse('${cloudUrlOf(config)}/cloud/v1/plans'))
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) return CloudPlans.fallback;
    return CloudPlans.fromJson(jsonDecode(r.body) as Map<String, Object?>);
  } on Object {
    return CloudPlans.fallback;
  }
});

/// The move this device made or followed (to show "Finish moving"), refreshed on demand.
final moveStateProvider = FutureProvider<MoveState?>((ref) async {
  final liso = ref.watch(lisoOrNullProvider);
  ref.watch(lisoStateProvider);
  if (liso == null || !liso.hasAccount) return null;
  return liso.moves.state();
});

/// A move notice for this device to follow (from the synced settings record or a server
/// refusal), or null. Rechecks after vault changes and sync errors.
final movedNoticeProvider = NotifierProvider<MovedNoticeNotifier, MovedNotice?>(
  MovedNoticeNotifier.new,
);

class MovedNoticeNotifier extends Notifier<MovedNotice?> {
  @override
  MovedNotice? build() {
    final liso = ref.watch(lisoOrNullProvider);
    ref.watch(lisoStateProvider);
    if (liso == null || !liso.isUnlocked || liso.moves.isRunning) return null;
    Timer? debounce;
    void recheck() {
      debounce?.cancel();
      debounce = Timer(const Duration(milliseconds: 400), () async {
        if (!liso.isUnlocked || liso.moves.isRunning) return;
        try {
          final n = await liso.moves.knownNotice();
          if (ref.mounted) state = n;
        } on Object {
          // keep the last value
        }
      });
    }

    final subs = [
      liso.changes.listen((c) {
        if (c.vaultId == liso.personalVaultId) recheck();
      }),
      liso.syncEvents.listen((e) {
        if (e is SyncError) recheck();
      }),
    ];
    ref.onDispose(() {
      debounce?.cancel();
      for (final s in subs) {
        unawaited(s.cancel());
      }
    });
    recheck();
    return null;
  }

  void clear() => state = null;
}

/// A running move (kept alive while the user leaves the wizard).
class MoveRun {
  const MoveRun({
    this.running = false,
    this.progress,
    this.error,
    this.done = false,
    this.phrase,
  });

  final bool running;
  final MoveProgress? progress;
  final Object? error;
  final bool done;

  /// The recovery phrase entered for the move, kept in memory only so the Emergency Kit can
  /// be saved at the end. Cleared after 10 minutes or once the kit is saved.
  final String? phrase;

  MoveRun copyWith({
    bool? running,
    MoveProgress? progress,
    Object? error,
    bool clearError = false,
    bool? done,
    String? phrase,
    bool clearPhrase = false,
  }) => MoveRun(
    running: running ?? this.running,
    progress: progress ?? this.progress,
    error: clearError ? null : (error ?? this.error),
    done: done ?? this.done,
    phrase: clearPhrase ? null : (phrase ?? this.phrase),
  );
}

final moveRunProvider = NotifierProvider<MoveRunner, MoveRun>(MoveRunner.new);

class MoveRunner extends Notifier<MoveRun> {
  MoveCancelToken? _cancel;
  Timer? _forget;

  @override
  MoveRun build() {
    ref.onDispose(() => _forget?.cancel());
    return const MoveRun();
  }

  /// Runs the move. Errors land in [MoveRun.error]; nothing on the device changes on failure.
  Future<void> start({
    required String phrase,
    Set<String> skipVaults = const {},
    Set<String> skipFiles = const {},
    bool copySharedWithMe = true,
    bool allowUnreachableSource = false,
  }) async {
    if (state.running) return;
    final liso = ref.read(lisoProvider).requireValue;
    final config = ref.read(appConfigProvider);
    _cancel = MoveCancelToken();
    state = MoveRun(running: true, phrase: phrase);
    final sub = liso.moves.progress.listen((p) {
      if (ref.mounted) state = state.copyWith(progress: p);
    });
    try {
      await liso.moves.moveTo(
        Uri.parse(cloudUrlOf(config)),
        recoveryPhrase: phrase,
        skipVaults: skipVaults,
        skipFiles: skipFiles,
        copySharedWithMe: copySharedWithMe,
        allowUnreachableSource: allowUnreachableSource,
        cancel: _cancel,
      );
      ref.read(lisoProvider.notifier).adoptServer(ServerMode.cloud);
      state = state.copyWith(running: false, done: true);
      _forget?.cancel();
      _forget = Timer(const Duration(minutes: 10), forgetPhrase);
    } on Object catch (e) {
      state = state.copyWith(running: false, error: e);
    } finally {
      await sub.cancel();
      ref.invalidate(moveStateProvider);
    }
  }

  /// Stops the copy and deletes the copy on Liso Cloud. Nothing changes on this device.
  Future<void> cancel() async {
    _cancel?.cancel();
    final liso = ref.read(lisoProvider).requireValue;
    while (liso.moves.isRunning) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await liso.moves.cancel();
    state = const MoveRun();
    ref.invalidate(moveStateProvider);
  }

  void forgetPhrase() {
    _forget?.cancel();
    if (ref.mounted) state = state.copyWith(clearPhrase: true);
  }

  void reset() {
    _forget?.cancel();
    state = const MoveRun();
  }
}

/// Follows a move made on another device. Returns when this device is on the new server.
Future<void> followMove(WidgetRef ref, MovedNotice notice) async {
  final liso = ref.read(lisoProvider).requireValue;
  final config = ref.read(appConfigProvider);
  await liso.moves.follow(notice);
  final cloud = cloudUrlOf(config);
  ref
      .read(lisoProvider.notifier)
      .adoptServer(
        notice.toServer == cloud ? ServerMode.cloud : ServerMode.selfHosted,
        selfHostedUrl: notice.toServer == cloud ? null : notice.toServer,
      );
  ref.read(movedNoticeProvider.notifier).clear();
  ref.invalidate(moveStateProvider);
}
