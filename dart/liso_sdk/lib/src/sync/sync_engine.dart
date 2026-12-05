// SPDX-License-Identifier: Apache-2.0
import 'dart:async';

import 'package:liso_contracts/liso_contracts.dart';

import '../core/errors.dart';
import '../core/ids.dart';
import '../core/mutex.dart';
import '../store/local_store.dart';
import '../transport/account_socket.dart';
import '../transport/api_client.dart';
import '../vault/vault_engine.dart';

/// Something the sync engine wants the app (or CLI) to know about.
sealed class SyncEvent {
  const SyncEvent();
}

class SyncSocketStatusChanged extends SyncEvent {
  const SyncSocketStatusChanged(this.status);
  final AccountSocketStatus status;
}

/// A vault finished a sync round (flush + catch-up).
class SyncVaultSynced extends SyncEvent {
  const SyncVaultSynced(this.vaultId, this.seq);
  final String vaultId;
  final int seq;
}

/// A concurrent edit was merged; [conflicts] lists unresolved per-field conflicts kept in the
/// record (RECORDS.md §5) for the banner.
class SyncRecordMerged extends SyncEvent {
  const SyncRecordMerged(this.vaultId, this.recordId);
  final String vaultId;
  final String recordId;
}

/// The server refused a local change; it was reverted to the last synced version.
class SyncMutationRejected extends SyncEvent {
  const SyncMutationRejected(this.vaultId, this.recordId, this.code);
  final String vaultId;
  final String recordId;
  final String code;
}

/// The server returned older data than this device already saw (PLAN §5.4).
class SyncRollbackDetected extends SyncEvent {
  const SyncRollbackDetected(this.vaultId, this.message);
  final String vaultId;
  final String message;
}

/// Audit C6d (D3 default): a shared vault epoch was opened using an unverified (first-seen)
/// member's pinned key. Access is not blocked; surface a warning so the user can compare
/// Safety Numbers.
class SyncUnverifiedEpochSigner extends SyncEvent {
  const SyncUnverifiedEpochSigner({
    required this.vaultId,
    required this.epoch,
    required this.signerAccountId,
  });
  final String vaultId;
  final int epoch;
  final String signerAccountId;
}

/// This device was revoked; the owner of the engine wipes local data.
class SyncDeviceRevoked extends SyncEvent {
  const SyncDeviceRevoked();
}

/// Another device of this account was revoked.
class SyncOtherDeviceRevoked extends SyncEvent {
  const SyncOtherDeviceRevoked(this.deviceId);
  final String deviceId;
}

class SyncAccountUpdated extends SyncEvent {
  const SyncAccountUpdated(this.fields, this.bundleVersion);
  final List<AccountUpdateField> fields;
  final int bundleVersion;
}

class SyncAccountDeleted extends SyncEvent {
  const SyncAccountDeleted();
}

class SyncInviteReceived extends SyncEvent {
  const SyncInviteReceived(this.invite);
  final VaultInvite invite;
}

class SyncMembershipChanged extends SyncEvent {
  const SyncMembershipChanged(this.event);
  final MembershipChangedEvent event;
}

class SyncError extends SyncEvent {
  const SyncError(this.error, [this.vaultId]);
  final Object error;
  final String? vaultId;
}

/// Converts a server vault detail into the stored form.
StoredVault storedVaultFromDetail(VaultDetail d) => StoredVault(
  vaultId: d.vaultId,
  kind: d.kind.wire,
  role: d.myRole.wire,
  ownerAccountId: d.ownerAccountId,
  currentEpoch: d.currentEpoch,
  sealedKeys: Map.of(d.mySealedVaultKeys),
  createdAt: d.createdAt,
);

/// Client sync engine (PLAN §6.4): flushes dirty records in idempotent batches, merges
/// conflicts, catches up by `since`, follows the account socket and detects rollbacks.
class SyncEngine {
  SyncEngine({
    required this.api,
    required this.engine,
    required this.store,
    required this.accountId,
    required this.deviceId,
    this.socket,
    this.clock = const SystemClock(),
    this.flushDelay = const Duration(milliseconds: 250),
  }) {
    _debounce = Debouncer(flushDelay, () {
      if (_running) unawaited(_flushAllSafe());
    });
  }

  final ApiClient api;
  final VaultEngine engine;
  final LocalStore store;
  final String accountId;
  final String deviceId;
  final AccountSocket? socket;
  final Clock clock;
  final Duration flushDelay;

  late final Debouncer _debounce;
  final Mutex _syncLock = Mutex();
  final _events = StreamController<SyncEvent>.broadcast();
  final List<StreamSubscription<Object?>> _subs = [];
  Timer? _retry;
  int _retryAttempt = 0;
  bool _running = false;
  bool _closed = false;

  Stream<SyncEvent> get events => _events.stream;

  void _emit(SyncEvent e) {
    if (!_closed) _events.add(e);
  }

  /// Hooks local writes, opens the account socket and runs a first full sync.
  Future<void> start({bool connectSocket = true}) async {
    if (_running) return;
    _running = true;
    engine.onLocalWrite = (_) => _debounce.trigger();
    _subs.add(
      engine.warnings.listen((w) {
        if (w.kind == 'rollback') {
          _emit(SyncRollbackDetected(w.vaultId, w.message));
        }
      }),
    );
    final s = socket;
    if (s != null && connectSocket) {
      _subs.add(s.events.listen((e) => unawaited(_onSocketEvent(e))));
      _subs.add(
        s.statusChanges.listen((st) {
          _emit(SyncSocketStatusChanged(st));
          if (st == AccountSocketStatus.connected) unawaited(syncAllSafe());
          if (st == AccountSocketStatus.closed) {
            if (s.lastCloseCode == LisoWsClose.deviceRevoked) {
              _emit(const SyncDeviceRevoked());
            } else if (s.lastCloseCode == LisoWsClose.accountDeleted) {
              _emit(const SyncAccountDeleted());
            }
          }
        }),
      );
      s.start();
      // A socket kept open while locked (Liso.keepAccountSocketWhenLocked) is already
      // connected, so no `connected` status arrives: catch up now, which also applies every
      // vault change announced while locked.
      if (s.status == AccountSocketStatus.connected) unawaited(syncAllSafe());
    } else {
      await syncAllSafe();
    }
  }

  /// Stops syncing. No timer (flush debounce, retry back-off, socket reconnect or ping) is left
  /// running afterwards, so a CLI process can exit once its work is done. With [keepSocket]
  /// the account socket stays open (its owner closes it later).
  Future<void> stop({bool keepSocket = false}) async {
    _running = false;
    _debounce.cancel();
    _retry?.cancel();
    _retry = null;
    engine.onLocalWrite = null;
    final subs = [..._subs];
    _subs.clear();
    for (final s in subs) {
      await s.cancel();
    }
    if (!keepSocket) await socket?.stop();
  }

  /// Stops and closes. With [keepSocket] the account socket is left open for its owner.
  Future<void> dispose({bool keepSocket = false}) async {
    await stop(keepSocket: keepSocket);
    _closed = true;
    if (!keepSocket) await socket?.dispose();
    await _events.close();
  }

  /// Refreshes the vault list, then flushes and catches up every vault.
  ///
  /// A vault that cannot be opened or synced (a signer's identity changed, a missing key
  /// epoch) is reported as a [SyncError] for that vault and skipped, so it never stops the
  /// other vaults from pushing and pulling. A retry is still scheduled for it.
  Future<void> syncAll() => _syncLock.run(() async {
    final failed = <Object>[];
    await _refreshVaults(failed);
    for (final v in engine.vaults) {
      if (v.localOnly) continue;
      final ok = await _isolate(v.vaultId, failed, () async {
        await _flush(v.vaultId);
        await _catchUp(v.vaultId);
      });
      if (!ok) continue;
      _emit(
        SyncVaultSynced(v.vaultId, engine.vaultOrNull(v.vaultId)?.lastSeq ?? 0),
      );
    }
    if (failed.isNotEmpty) throw _PartialSyncFailure(failed);
  });

  /// Errors that affect the whole account or connection; everything else is per vault.
  static bool _isGlobal(Object e) =>
      e is LisoDeviceRevokedException ||
      e is LisoClientOutdatedException ||
      e is LisoNetworkException ||
      e is LisoAuthException ||
      (e is LisoApiException &&
          (e.code == ErrorCode.deviceRevoked ||
              e.code == ErrorCode.unauthorized));

  /// Runs [f] for one vault; a per-vault failure is emitted and collected instead of thrown.
  Future<bool> _isolate(
    String vaultId,
    List<Object> failed,
    Future<void> Function() f,
  ) async {
    try {
      await f();
      return true;
    } on Object catch (e) {
      if (_isGlobal(e)) rethrow;
      _emit(SyncError(e, vaultId));
      failed.add(e);
      return false;
    }
  }

  /// [syncAll] that reports errors as events and schedules a retry instead of throwing.
  Future<void> syncAllSafe() async {
    try {
      await syncAll();
      _retryAttempt = 0;
    } on Object catch (e) {
      _handleError(e);
    }
  }

  /// Flushes pending local changes of [vaultId] (all vaults when null).
  Future<void> flush([String? vaultId]) => _syncLock.run(() async {
    for (final v in vaultId == null ? engine.vaults : [engine.vault(vaultId)]) {
      if (!v.localOnly) await _flush(v.vaultId);
    }
  });

  Future<void> _flushAllSafe() async {
    try {
      await flush();
      _retryAttempt = 0;
    } on Object catch (e) {
      _handleError(e);
    }
  }

  /// Pulls changes of one vault.
  Future<void> catchUp(String vaultId) =>
      _syncLock.run(() => _catchUp(vaultId));

  void _handleError(Object e) {
    if (e is LisoDeviceRevokedException ||
        (e is LisoApiException && e.code == ErrorCode.deviceRevoked)) {
      _emit(const SyncDeviceRevoked());
      return;
    }
    // Per-vault failures were already emitted with their vault id; only schedule the retry.
    if (e is! _PartialSyncFailure) _emit(SyncError(e));
    if (!_running || e is LisoClientOutdatedException) return;
    _retry?.cancel();
    final delay = Duration(
      milliseconds: (1000 * (1 << (_retryAttempt < 6 ? _retryAttempt : 6))),
    );
    _retryAttempt++;
    _retry = Timer(delay, () {
      if (_running) unawaited(syncAllSafe());
    });
  }

  // ------------------------------------------------------------------ vault list

  Future<void> refreshVaults() => _syncLock.run(() async {
    final failed = <Object>[];
    await _refreshVaults(failed);
    if (failed.isNotEmpty) throw failed.first;
  });

  Future<void> _refreshVaults(List<Object> failed) async {
    final summaries = await api.vaults();
    final active = {
      for (final s in summaries)
        if (s.status == MemberStatus.active) s.vaultId,
    };
    for (final id in active) {
      await _isolate(id, failed, () => _refreshVault(id));
    }
    for (final v in engine.vaults) {
      if (!v.localOnly && !active.contains(v.vaultId)) {
        await engine.removeVault(v.vaultId);
      }
    }
  }

  Future<void> _refreshVault(String vaultId) async {
    final d = await api.vault(vaultId);
    await engine.upsertVault(storedVaultFromDetail(d));
  }

  // ------------------------------------------------------------------ flush

  static const int _maxBatchBytes = 6 * 1024 * 1024;

  Future<void> _flush(String vaultId) async {
    for (var round = 0; round < 6; round++) {
      final batch = await engine.exclusive(() => _preparePending(vaultId));
      if (batch.isEmpty) return;
      var refreshed = false;
      for (final chunk in _chunks(batch)) {
        final res = await api.mutate(vaultId, [
          for (final m in chunk)
            Mutation(
              mutationId: m.mutationId,
              recordId: m.recordId,
              recordType: m.recordType,
              expectedRev: m.expectedRev,
              keyEpoch: m.keyEpoch,
              ciphertext: m.ciphertext == null ? null : b64(m.ciphertext!),
              delete: m.ciphertext == null ? true : null,
              fileIds: m.fileIds.isEmpty ? null : m.fileIds,
            ),
        ]);
        final byId = {for (final m in chunk) m.mutationId: m};
        var needRefresh = false;
        await engine.exclusive(() async {
          for (final r in res.results) {
            final m = byId[r.mutationId];
            if (m == null) continue;
            needRefresh |= await _applyResult(vaultId, m, r);
          }
          final v = engine.vaultOrNull(vaultId);
          if (v != null && res.seq > v.maxSeqSeen) {
            v.maxSeqSeen = res.seq;
            await engine.saveVaultStateLocked(v);
          }
        });
        if (needRefresh && !refreshed) {
          refreshed = true;
          await _refreshVault(vaultId);
          await engine.exclusive(() async {
            for (final m in await store.dirtyRecords(vaultId)) {
              await engine.reencryptLocked(vaultId, m.recordId);
            }
          });
        }
      }
    }
  }

  Iterable<List<PendingMutation>> _chunks(List<PendingMutation> all) sync* {
    var cur = <PendingMutation>[];
    var bytes = 0;
    for (final m in all) {
      final size = (m.ciphertext?.length ?? 0) * 4 ~/ 3 + 256;
      if (cur.isNotEmpty &&
          (cur.length >= LisoLimits.maxMutationsPerBatch ||
              bytes + size > _maxBatchBytes)) {
        yield cur;
        cur = [];
        bytes = 0;
      }
      cur.add(m);
      bytes += size;
    }
    if (cur.isNotEmpty) yield cur;
  }

  /// Creates pending mutations for dirty rows (persisted before sending so retries reuse the
  /// same `mutation_id`) and returns everything to send. Caller holds the engine lock.
  Future<List<PendingMutation>> _preparePending(String vaultId) async {
    final existing = {
      for (final m in await store.pendingMutations(vaultId)) m.recordId: m,
    };
    final dirty = await store.dirtyRecords(vaultId);
    final dirtyIds = {for (final r in dirty) r.recordId};
    for (final m in existing.values.toList()) {
      if (!dirtyIds.contains(m.recordId)) {
        await store.deletePendingMutation(vaultId, m.recordId);
        existing.remove(m.recordId);
      }
    }
    for (final r in dirty) {
      if (existing.containsKey(r.recordId)) continue;
      final m = PendingMutation(
        vaultId: vaultId,
        recordId: r.recordId,
        mutationId: newUuidV7(clock: clock),
        recordType: r.recordType,
        expectedRev: r.serverRev,
        keyEpoch: r.keyEpoch,
        ciphertext: r.ciphertext,
        fileIds: r.fileIds,
        createdAt: clock.nowMs(),
      );
      existing[r.recordId] = m;
    }
    final out = existing.values.toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    for (final m in out) {
      m.attempts++;
      await store.putPendingMutation(m);
    }
    return out;
  }

  /// Returns true when the vault detail must be refreshed (stale key epoch).
  Future<bool> _applyResult(
    String vaultId,
    PendingMutation m,
    MutationResult r,
  ) async {
    switch (r.status) {
      case MutationStatus.applied:
        final rec = r.record;
        if (rec != null) await engine.markAppliedLocked(m, rec);
        return false;
      case MutationStatus.conflict:
        final rec = r.record;
        final row = await store.record(vaultId, m.recordId);
        if (rec == null) {
          await engine.resetToCreateLocked(vaultId, m.recordId);
        } else if (row != null &&
            rec.rev == row.serverRev &&
            rec.deletedAt != null &&
            m.isDelete) {
          await engine.forceApplyLocked(
            vaultId,
            rec,
          ); // already deleted on the server
        } else {
          await store.deletePendingMutation(vaultId, m.recordId);
          final outcome = await engine.applyRemoteLocked(vaultId, rec);
          if (outcome == RemoteApplyOutcome.merged ||
              outcome == RemoteApplyOutcome.keptLocal) {
            _emit(SyncRecordMerged(vaultId, m.recordId));
          }
        }
        return false;
      case MutationStatus.rejected:
        final code = r.error;
        if (code == ErrorCode.staleKeyEpoch) {
          await store.deletePendingMutation(vaultId, m.recordId);
          return true;
        }
        if (code == ErrorCode.uploadIncomplete) {
          await store.deletePendingMutation(vaultId, m.recordId);
          _emit(SyncMutationRejected(vaultId, m.recordId, code!.wire));
          return false;
        }
        if (code == ErrorCode.deviceRevoked) {
          throw const LisoDeviceRevokedException();
        }
        await engine.revertLocked(vaultId, m.recordId);
        _emit(
          SyncMutationRejected(vaultId, m.recordId, code?.wire ?? 'rejected'),
        );
        return false;
    }
  }

  // ------------------------------------------------------------------ catch-up

  Future<void> _catchUp(String vaultId) async {
    var refreshed = false;
    for (;;) {
      final v = engine.vaultOrNull(vaultId);
      if (v == null) return;
      final page = await api.changes(vaultId, since: v.lastSeq);
      if (page.currentSeq < v.maxSeqSeen) {
        _emit(
          SyncRollbackDetected(
            vaultId,
            'server seq ${page.currentSeq} is below seq ${v.maxSeqSeen} seen before',
          ),
        );
        return;
      }
      if (page.currentEpoch > v.currentEpoch && !refreshed) {
        refreshed = true;
        await _refreshVault(vaultId);
        continue;
      }
      await engine.exclusive(() async {
        final cur = engine.vaultOrNull(vaultId);
        if (cur == null) return;
        for (final r in page.records) {
          await _applyOne(vaultId, r);
        }
        if (page.nextSince > cur.lastSeq) cur.lastSeq = page.nextSince;
        if (page.currentSeq > cur.maxSeqSeen) cur.maxSeqSeen = page.currentSeq;
        await engine.saveVaultStateLocked(cur);
      });
      if (!page.hasMore) return;
    }
  }

  Future<void> _applyOne(String vaultId, VaultRecord r) async {
    final outcome = await engine.applyRemoteLocked(vaultId, r);
    if (outcome == RemoteApplyOutcome.merged ||
        outcome == RemoteApplyOutcome.keptLocal) {
      _emit(SyncRecordMerged(vaultId, r.recordId));
    }
  }

  // ------------------------------------------------------------------ socket events

  Future<void> _onSocketEvent(WsServerMessage e) async {
    try {
      switch (e) {
        case VaultChangedEvent():
          await _onVaultChanged(e);
        case MembershipChangedEvent():
          _emit(SyncMembershipChanged(e));
          await _syncLock.run(() async {
            final gone =
                e.accountId == accountId &&
                (e.change == MembershipChange.removed ||
                    e.change == MembershipChange.left ||
                    e.change == MembershipChange.deleted);
            if (gone || e.change == MembershipChange.deleted) {
              await engine.removeVault(e.vaultId);
              return;
            }
            if (e.change == MembershipChange.invited ||
                e.change == MembershipChange.declined) {
              return;
            }
            await _refreshVault(e.vaultId);
            await _catchUp(e.vaultId);
          });
        case DeviceRevokedEvent():
          if (e.deviceId == deviceId) {
            _emit(const SyncDeviceRevoked());
          } else {
            _emit(SyncOtherDeviceRevoked(e.deviceId));
          }
        case AccountUpdatedEvent():
          _emit(SyncAccountUpdated(e.fields, e.bundleVersion));
        case InviteEvent():
          _emit(SyncInviteReceived(e.invite));
        default:
          break;
      }
    } on Object catch (err) {
      _handleError(err);
    }
  }

  Future<void> _onVaultChanged(VaultChangedEvent e) => _syncLock.run(() async {
    final v = engine.vaultOrNull(e.vaultId);
    if (v == null) {
      final failed = <Object>[];
      await _refreshVaults(failed);
      if (engine.vaultOrNull(e.vaultId) != null) await _catchUp(e.vaultId);
      if (failed.isNotEmpty) throw _PartialSyncFailure(failed);
      return;
    }
    if (e.seq <= v.lastSeq) return;
    final recs = [...e.records]..sort((a, b) => a.seq.compareTo(b.seq));
    final contiguous =
        !e.pull &&
        recs.isNotEmpty &&
        recs.first.seq == v.lastSeq + 1 &&
        recs.last.seq == e.seq &&
        _isContiguous(recs) &&
        recs.every((r) => r.keyEpoch <= v.currentEpoch);
    if (!contiguous) {
      await _catchUp(e.vaultId);
      return;
    }
    await engine.exclusive(() async {
      final cur = engine.vaultOrNull(e.vaultId);
      if (cur == null) return;
      for (final r in recs) {
        await _applyOne(e.vaultId, r);
      }
      cur.lastSeq = e.seq;
      if (e.seq > cur.maxSeqSeen) cur.maxSeqSeen = e.seq;
      await engine.saveVaultStateLocked(cur);
    });
    _emit(SyncVaultSynced(e.vaultId, e.seq));
  });

  static bool _isContiguous(List<VaultRecord> recs) {
    for (var i = 1; i < recs.length; i++) {
      if (recs[i].seq != recs[i - 1].seq + 1) return false;
    }
    return true;
  }
}

/// Some vaults failed in [SyncEngine.syncAll] (each already reported); triggers the retry.
class _PartialSyncFailure implements Exception {
  const _PartialSyncFailure(this.errors);
  final List<Object> errors;

  @override
  String toString() =>
      'sync failed for ${errors.length} vault(s): ${errors.first}';
}
