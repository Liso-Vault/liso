// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/crypto_jobs.dart';
import '../core/errors.dart';
import '../core/ids.dart';
import '../core/wire_formats.dart';
import '../liso.dart';
import '../store/local_store.dart';
import '../sync/sync_engine.dart';
import '../transport/api_client.dart';
import '../transport/session.dart';
import '../vault/keyring.dart';
import '../vault/vault_engine.dart';

/// Settings-record pref (personal vault) that tells this account's other devices where the
/// account moved (crypto-spec §15.10). Encrypted like every record, so only the account's own
/// devices can write or read it, and it works with servers that predate `POST /v1/account/moved`.
const String movedPrefKey = 'account.moved';

/// Where a moved account went, from the encrypted settings pref or a server's signed notice.
class MovedNotice {
  const MovedNotice({
    required this.toServer,
    required this.movedAt,
    this.fromDevice,
    this.vaultMap = const {},
    this.dropped = const [],
  });

  factory MovedNotice.fromJson(Map<String, Object?> j) => MovedNotice(
    toServer: j['to_server']! as String,
    movedAt: (j['moved_at']! as num).toInt(),
    fromDevice: j['from_device'] as String?,
    vaultMap: {
      for (final e in ((j['vault_map'] as Map?) ?? const {}).entries)
        e.key as String: e.value as String,
    },
    dropped: [for (final e in (j['dropped'] as List?) ?? const []) e as String],
  );

  /// Base URL of the server the account moved to.
  final String toServer;
  final int movedAt;

  /// Name of the device that moved the account, when known.
  final String? fromDevice;

  /// Vaults that got a new id on the new server (old id → new id).
  final Map<String, String> vaultMap;

  /// Vaults that did not move (they stay on the old server).
  final List<String> dropped;

  Map<String, Object?> toJson() => {
    'to_server': toServer,
    'moved_at': movedAt,
    if (fromDevice != null) 'from_device': fromDevice,
    if (vaultMap.isNotEmpty) 'vault_map': vaultMap,
    if (dropped.isNotEmpty) 'dropped': dropped,
  };
}

/// Accepts only https targets, plus plain http on this machine (local development).
bool isAllowedMoveTarget(String url) {
  final u = Uri.tryParse(url);
  if (u == null || !u.hasAuthority) return false;
  if (u.scheme == 'https') return true;
  return u.scheme == 'http' &&
      (u.host == 'localhost' || u.host == '127.0.0.1' || u.host == '::1');
}

/// One vault as the move sees it.
class MoveVault {
  const MoveVault({
    required this.vaultId,
    required this.name,
    required this.personal,
    required this.owned,
    required this.items,
    required this.files,
    required this.fileBytes,
  });

  final String vaultId;
  final String? name;

  /// Personal-kind vault (only this account can open it).
  final bool personal;

  /// Owned by this account. A shared vault someone else owns moves only as a copy.
  final bool owned;
  final int items;
  final int files;

  /// Plaintext bytes of this vault's files.
  final int fileBytes;

  bool get sharedWithMe => !owned;
}

/// What a move would copy, measured on this device (and the old server when reachable).
class MoveInventory {
  const MoveInventory({
    required this.sourceUrl,
    required this.vaults,
    required this.items,
    required this.files,
    required this.fileBytes,
    required this.largestFileBytes,
    required this.totpCount,
    required this.unsupportedRecords,
    required this.pendingChanges,
    required this.travelModeOn,
    required this.sourceReachable,
    this.otherDevices,
    this.sends,
    this.emergencyContacts,
  });

  /// The old server, or null for This Device Only.
  final String? sourceUrl;
  final List<MoveVault> vaults;
  final int items;
  final int files;
  final int fileBytes;
  final int largestFileBytes;

  /// Items holding a 2FA secret (they move; showing codes may need a paid plan on the target).
  final int totpCount;

  /// Records written by a newer app that this build cannot re-encrypt.
  final int unsupportedRecords;

  /// Local changes the old server has not acknowledged yet.
  final int pendingChanges;
  final bool travelModeOn;

  /// The old server answered (always true for This Device Only).
  final bool sourceReachable;
  final int? otherDevices;
  final int? sends;
  final int? emergencyContacts;

  bool get localOnly => sourceUrl == null;
  int get ownedVaults => vaults.where((v) => v.owned).length;
  int get sharedWithMe => vaults.where((v) => v.sharedWithMe).length;
}

enum MoveStage {
  register,
  vaults,
  records,
  files,
  verify,
  notice,
  switching,
  done,
}

class MoveProgress {
  const MoveProgress(
    this.stage, {
    this.done = 0,
    this.total = 0,
    this.bytesDone = 0,
    this.bytesTotal = 0,
  });

  final MoveStage stage;
  final int done;
  final int total;
  final int bytesDone;
  final int bytesTotal;

  double get fraction {
    if (bytesTotal > 0) return (bytesDone / bytesTotal).clamp(0, 1).toDouble();
    if (total > 0) return (done / total).clamp(0, 1).toDouble();
    return 0;
  }
}

enum MoveFailure {
  /// The recovery phrase does not belong to this account.
  wrongPhrase,

  /// Travel Mode hides vaults; turn it off first.
  travelMode,

  /// The account id is registered on the target with other keys.
  accountIdTaken,

  /// The target refused because of a plan limit (see [MoveException.details]).
  quota,

  /// The copy on the target did not match after several passes.
  verifyFailed,

  /// The move was cancelled.
  cancelled,

  /// No move to resume, or the account is already on the target.
  nothingToDo,
}

class MoveException extends LisoSdkException {
  const MoveException(this.failure, String message, {this.details})
    : super(message);
  final MoveFailure failure;
  final Object? details;

  @override
  String toString() => 'MoveException(${failure.name}): $message';
}

/// Cooperative cancel flag for [MoveService.moveTo].
class MoveCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// The persisted move (LocalStore meta `move.state`). Holds no secrets.
class MoveState {
  MoveState({
    required this.target,
    required this.sourceUrl,
    required this.phase,
    required this.startedAt,
    Map<String, String>? vaultMap,
    this.finishedAt,
    this.skippedFiles = 0,
  }) : vaultMap = vaultMap ?? {};

  factory MoveState.fromJson(Map<String, Object?> j) => MoveState(
    target: j['target']! as String,
    sourceUrl: j['source_url'] as String?,
    phase: j['phase']! as String,
    startedAt: (j['started_at']! as num).toInt(),
    finishedAt: (j['finished_at'] as num?)?.toInt(),
    skippedFiles: (j['skipped_files'] as num?)?.toInt() ?? 0,
    vaultMap: {
      for (final e in ((j['vault_map'] as Map?) ?? const {}).entries)
        e.key as String: e.value as String,
    },
  );

  static const String copying = 'copying';
  static const String done = 'done';

  final String target;

  /// The old server, null for This Device Only.
  final String? sourceUrl;
  String phase;
  final int startedAt;
  int? finishedAt;
  int skippedFiles;
  final Map<String, String> vaultMap;

  bool get isDone => phase == done;

  Map<String, Object?> toJson() => {
    'target': target,
    'source_url': sourceUrl,
    'phase': phase,
    'started_at': startedAt,
    'finished_at': finishedAt,
    'skipped_files': skippedFiles,
    'vault_map': vaultMap,
  };
}

/// Moves this account to another server (normally Liso Cloud) and lets its other devices
/// follow (docs/superpowers/plans/2026-12-04-move-to-liso-cloud.md).
///
/// The account keeps its id, keys, Liso ID, recovery phrase, master password and device ids.
/// Every record is re-encrypted on this device at rev 1 under a fresh vault key (epoch 1);
/// file blobs are copied byte for byte with their keys re-wrapped. Nothing local changes until
/// the copy on the target matches the replica record for record; then one store transaction
/// switches the account over. The old copy stays until [removeOldCopy].
class MoveService {
  MoveService(this.liso);

  final Liso liso;

  static const String stateKey = 'move.state';
  static const String noticeKey = 'move.notice';
  static const int _maxBatch = 100;
  static const int _maxBatchBytes = 6 * 1024 * 1024;
  static const int _passes = 5;

  final _progress = StreamController<MoveProgress>.broadcast();

  /// Progress of the running move.
  Stream<MoveProgress> get progress => _progress.stream;

  bool _running = false;
  bool get isRunning => _running;

  // ------------------------------------------------------------------ state

  Future<MoveState?> state() async {
    final s = await liso.store.getMeta(stateKey);
    if (s == null) return null;
    try {
      return MoveState.fromJson(jsonDecode(s) as Map<String, Object?>);
    } on Object {
      return null;
    }
  }

  Future<void> _saveState(MoveState? s) =>
      liso.store.putMeta(stateKey, s == null ? null : jsonEncode(s.toJson()));

  /// Forgets a finished move (after the old copy was removed or the user dismissed it).
  Future<void> clearState() => _saveState(null);

  // ------------------------------------------------------------------ check

  /// Measures what would move. Syncs first when self-hosted and the server is reachable.
  Future<MoveInventory> inventory({bool sync = true}) async {
    final source = liso.isLocalOnly ? null : liso.account?.serverUrl;
    var reachable = true;
    int? devices;
    int? sends;
    int? emergency;
    if (source != null) {
      try {
        if (sync) await liso.syncNow();
        final api = liso.requireApi;
        devices = (await api.devices())
            .where((d) => d.revokedAt == null && d.deviceId != liso.deviceId)
            .length;
        try {
          sends = (await api.listSends()).length;
        } on Object {
          sends = null;
        }
        try {
          emergency =
              (await api.emergencyContacts()).length +
              (await api.emergencyGranted()).length;
        } on Object {
          emergency = null;
        }
      } on LisoNetworkException {
        reachable = false;
      } on LisoApiException catch (e) {
        if (e.status >= 500) {
          reachable = false;
        } else {
          rethrow;
        }
      }
    }
    final e = liso.engine;
    final vaults = <MoveVault>[];
    var items = 0, files = 0, bytes = 0, largest = 0, totp = 0, unsupported = 0;
    var pending = 0;
    for (final v in _orderedVaults()) {
      var vi = 0, vf = 0, vb = 0;
      String? name;
      for (final r in e.records(v.vaultId)) {
        if (r.dirty) pending++;
        final p = r.payload;
        if (p == null) {
          unsupported++;
          continue;
        }
        switch (p) {
          case ItemRecord():
            vi++;
            if (p.fields.any((f) => f.type == 'totp' || f.type == 'hotp')) {
              totp++;
            }
          case FileManifestRecord():
            vf++;
            vb += p.size;
            if (p.size > largest) largest = p.size;
          case VaultMetaRecord():
            name = p.nameValue;
          default:
            break;
        }
      }
      items += vi;
      files += vf;
      bytes += vb;
      vaults.add(
        MoveVault(
          vaultId: v.vaultId,
          name: name,
          personal: v.kind == VaultKind.personal.wire,
          owned: v.ownerAccountId == liso.accountId,
          items: vi,
          files: vf,
          fileBytes: vb,
        ),
      );
    }
    return MoveInventory(
      sourceUrl: source,
      vaults: vaults,
      items: items,
      files: files,
      fileBytes: bytes,
      largestFileBytes: largest,
      totpCount: totp,
      unsupportedRecords: unsupported,
      pendingChanges: pending,
      travelModeOn: liso.travelMode.isEnabled,
      sourceReachable: reachable,
      otherDevices: devices,
      sends: sends,
      emergencyContacts: emergency,
    );
  }

  List<StoredVault> _orderedVaults() {
    final all = liso.engine.vaults;
    all.sort((a, b) {
      if (a.vaultId == liso.personalVaultId) return -1;
      if (b.vaultId == liso.personalVaultId) return 1;
      return a.createdAt.compareTo(b.createdAt);
    });
    return all;
  }

  /// True when [phrase] is this account's recovery phrase. Runs on this device only.
  Future<bool> checkPhrase(String phrase) => liso.verifyRecoveryPhrase(phrase);

  // ------------------------------------------------------------------ move

  /// Copies the account to [target], verifies the copy, tells the old server and other devices
  /// (self-hosted), then switches this device over. Resumable: run it again after a crash or a
  /// network failure and it picks up where it stopped.
  ///
  /// - [recoveryPhrase] proves to the target that this account holds its recovery key.
  /// - [skipVaults]: vaults to leave behind (self-hosted only; This Device Only moves all).
  /// - [skipFiles]: file ids to leave behind (their records stay on the old server).
  /// - [copySharedWithMe]: also copy vaults other people shared with this account, as new
  ///   vaults it owns.
  /// - [allowUnreachableSource]: move what this device holds even if the old server is down.
  Future<void> moveTo(
    Uri target, {
    required String recoveryPhrase,
    Set<String> skipVaults = const {},
    Set<String> skipFiles = const {},
    bool copySharedWithMe = true,
    bool allowUnreachableSource = false,
    MoveCancelToken? cancel,
  }) async {
    if (_running) throw const LisoStateException('a move is already running');
    _running = true;
    try {
      await _moveTo(
        target,
        recoveryPhrase: recoveryPhrase,
        skipVaults: liso.isLocalOnly ? const {} : skipVaults,
        skipFiles: skipFiles,
        copySharedWithMe: copySharedWithMe,
        allowUnreachableSource: allowUnreachableSource,
        cancel: cancel ?? MoveCancelToken(),
      );
    } finally {
      _running = false;
    }
  }

  void _emit(MoveProgress p) {
    if (!_progress.isClosed) _progress.add(p);
  }

  void _checkCancel(MoveCancelToken c) {
    if (c.isCancelled) {
      throw const MoveException(MoveFailure.cancelled, 'move cancelled');
    }
  }

  Future<void> _moveTo(
    Uri target, {
    required String recoveryPhrase,
    required Set<String> skipVaults,
    required Set<String> skipFiles,
    required bool copySharedWithMe,
    required bool allowUnreachableSource,
    required MoveCancelToken cancel,
  }) async {
    final acc = liso.account ?? (throw const LisoStateException('no account'));
    final targetUrl = ApiClient(serverUrl: target).serverUrl.toString();
    if (!isAllowedMoveTarget(targetUrl)) {
      throw ArgumentError.value(target, 'target', 'must use https');
    }
    if (acc.serverUrl == targetUrl) {
      throw const MoveException(
        MoveFailure.nothingToDo,
        'the account is already on this server',
      );
    }
    if (liso.travelMode.isEnabled) {
      throw const MoveException(
        MoveFailure.travelMode,
        'turn off Travel Mode before moving',
      );
    }
    if (!await liso.verifyRecoveryPhrase(recoveryPhrase)) {
      throw const MoveException(
        MoveFailure.wrongPhrase,
        'this recovery phrase does not belong to the account',
      );
    }
    final source = acc.serverUrl;
    if (source != null) {
      try {
        await _syncSource();
      } on Object {
        if (!allowUnreachableSource) rethrow;
      }
    }
    final existing = await state();
    final st =
        (existing == null || existing.isDone || existing.target != targetUrl)
        ? MoveState(
            target: targetUrl,
            sourceUrl: source,
            phase: MoveState.copying,
            startedAt: liso.clock.nowMs(),
          )
        : existing;
    await _saveState(st);
    _bytesDone = 0;

    final api = ApiClient(
      serverUrl: target,
      httpClient: liso.config.httpClient,
      clientVersion: liso.config.clientVersion,
    );
    SessionManager? session;
    final keys = <String, EpochKeys>{};
    try {
      _emit(const MoveProgress(MoveStage.register));
      final info = await _register(api, recoveryPhrase);
      session = await liso.moveSession(api);
      _checkCancel(cancel);

      _emit(const MoveProgress(MoveStage.vaults));
      final plan = _plan(skipVaults, copySharedWithMe);
      final details = await _ensureVaults(api, plan, st, keys);
      await _saveState(st);
      _checkCancel(cancel);

      await _copyAll(api, plan, st, keys, skipFiles, cancel);

      if (source != null) {
        _emit(const MoveProgress(MoveStage.notice));
        await _writeNotice(targetUrl, st, plan, allowUnreachableSource);
        // Catch anything another device wrote meanwhile, then verify once more.
        await _copyAll(api, plan, st, keys, skipFiles, cancel);
      }

      _emit(const MoveProgress(MoveStage.switching));
      final personal =
          st.vaultMap[liso.personalVaultId] ?? liso.personalVaultId;
      final targetVaults = {for (final d in details.values) d.vaultId: d};
      await liso.moveRehome(
        serverUrl: targetUrl,
        info: info,
        personalVaultId: personal,
        prepare: (store) => _resetReplica(store, targetVaults, st.vaultMap),
      );
      st
        ..phase = MoveState.done
        ..finishedAt = liso.clock.nowMs();
      await _saveState(st);
      await liso.store.putMeta(noticeKey, null);
      try {
        await liso.syncNow();
      } on Object {
        // the first sync retries on its own
      }
      _emit(const MoveProgress(MoveStage.done, done: 1, total: 1));
    } on LisoApiException catch (e) {
      if (e.code == ErrorCode.quotaExceeded) {
        throw MoveException(
          MoveFailure.quota,
          'the target refused because of a plan limit',
          details: e.details,
        );
      }
      rethrow;
    } finally {
      session?.dispose();
      for (final k in keys.values) {
        k.dispose();
      }
      api.close();
    }
  }

  /// Registers the account on the target with the same ids, keys and bundle, or resumes an
  /// earlier attempt. Returns the target's [AccountInfo].
  Future<AccountInfo> _register(ApiClient api, String phrase) async {
    final acc = liso.account!;
    final i = acc.info;
    final seed = await mnemonicToSeedOffloaded(
      phrase,
      isolate: liso.config.kdfInIsolate,
    );
    final rauth = cr.deriveRecoveryAuthKeyPair(seed);
    final pqRauth = cr.derivePqRecoveryAuthKeyPair(seed);
    cr.wipe(seed);
    try {
      if (b64(rauth.publicKey) != i.recoveryAuthPubkey ||
          b64(pqRauth.publicKey) != i.pqRecoveryAuthPubkey) {
        throw const MoveException(
          MoveFailure.wrongPhrase,
          'this recovery phrase does not belong to the account',
        );
      }
      final ch = await api.challenge();
      final stmt = RegisterStatement(
        challenge: ch.challenge,
        accountId: i.accountId,
        lisoId: i.lisoId,
        identityPubkey: i.identityPubkey,
        recoveryAuthPubkey: i.recoveryAuthPubkey,
        pqSharingPubkey: i.pqSharingPubkey,
        pqIdentityPubkey: i.pqIdentityPubkey,
        pqRecoveryAuthPubkey: i.pqRecoveryAuthPubkey,
        keyBindingSig: i.keyBindingSig,
        pqKeyBindingSig: i.pqKeyBindingSig,
      );
      final msg = signingBytes(SignaturePurpose.register, stmt.toJson());
      try {
        final res = await api.register(
          RegisterRequest(
            accountId: i.accountId,
            lisoId: i.lisoId,
            identityPubkey: i.identityPubkey,
            recoveryAuthPubkey: i.recoveryAuthPubkey,
            pqSharingPubkey: i.pqSharingPubkey,
            pqIdentityPubkey: i.pqIdentityPubkey,
            pqRecoveryAuthPubkey: i.pqRecoveryAuthPubkey,
            keyBindingSig: i.keyBindingSig,
            pqKeyBindingSig: i.pqKeyBindingSig,
            bundle: i.bundle,
            challenge: ch.challenge,
            recoverySignature: b64(cr.signDetached(msg, rauth.secretKey)),
            pqRecoverySignature: b64(
              cr.mldsa65Sign(
                msg,
                pqRauth.secretKey,
                publicKey: pqRauth.publicKey,
              ),
            ),
            device: await liso.moveEnrollRequest(),
          ),
        );
        return res.account;
      } on LisoApiException catch (e) {
        if (e.code != ErrorCode.accountExists) rethrow;
        return await _resume(api);
      }
    } finally {
      cr.wipe(rauth.secretKey);
      cr.wipe(rauth.seed);
      cr.wipe(pqRauth.secretKey);
      cr.wipe(pqRauth.seed);
    }
  }

  /// The account id is already on the target: continue if it is ours, enrolling this device
  /// when an earlier attempt ran from another one.
  Future<AccountInfo> _resume(ApiClient api) async {
    final s = await liso.moveSession(api);
    try {
      try {
        await s.token(forceRefresh: true);
      } on LisoApiException catch (e) {
        if (e.status != 401 && e.status != 403 && e.status != 404) rethrow;
        try {
          s.adopt(
            (await api.enrollDevice(await liso.moveEnrollRequest())).session,
          );
        } on LisoApiException catch (e2) {
          if (e2.code == ErrorCode.deviceExists) rethrow;
          throw const MoveException(
            MoveFailure.accountIdTaken,
            "this account's id is registered on the target with other keys",
          );
        }
      }
      final info = await api.account();
      if (info.identityPubkey != liso.account!.info.identityPubkey ||
          info.pqIdentityPubkey != liso.account!.info.pqIdentityPubkey) {
        throw const MoveException(
          MoveFailure.accountIdTaken,
          "this account's id is registered on the target with other keys",
        );
      }
      return info;
    } finally {
      s.dispose();
    }
  }

  /// Source vaults that move, in order (personal vault first).
  List<StoredVault> _plan(Set<String> skip, bool copySharedWithMe) => [
    for (final v in _orderedVaults())
      if (!skip.contains(v.vaultId) &&
          (v.ownerAccountId == liso.accountId || copySharedWithMe))
        v,
  ];

  /// Makes sure every planned vault exists on the target and opens its epoch-1 key.
  Future<Map<String, VaultDetail>> _ensureVaults(
    ApiClient api,
    List<StoredVault> plan,
    MoveState st,
    Map<String, EpochKeys> keys,
  ) async {
    final mine = {
      for (final s in await api.vaults())
        if (s.role == VaultRole.owner && s.status == MemberStatus.active)
          s.vaultId,
    };
    final out = <String, VaultDetail>{};
    final k = liso.keys;
    for (final v in plan) {
      final owned = v.ownerAccountId == liso.accountId;
      var id = st.vaultMap[v.vaultId] ?? (owned ? v.vaultId : null);
      VaultDetail? d;
      if (id != null && mine.contains(id)) d = await api.vault(id);
      if (d == null) {
        final personal = v.kind == VaultKind.personal.wire;
        for (var attempt = 0; d == null; attempt++) {
          id = (id == null || attempt > 0) ? newUuidV7(clock: liso.clock) : id;
          final vk = cr.generateKey();
          try {
            final entry = personal
                ? personalVaultKeyEntry(amk: k.amk, vaultId: id, vaultKey: vk)
                : sharedVaultKeyEntry(
                    vaultId: id,
                    epoch: 1,
                    vaultKey: vk,
                    signerIdentityPublicKey: k.identityPublicKey,
                    signerIdentitySecretKey: k.keyset.identitySecretKey,
                    signerPqIdentityPublicKey: k.pqIdentityPublicKey,
                    signerPqIdentitySecretKey: k.keyset.pqIdentitySecretKey,
                    recipientIdentityPublicKey: k.identityPublicKey,
                    recipientPqSharingPublicKey: k.pqSharingPublicKey,
                  );
            d = await api.createVault(
              VaultCreateRequest(
                vaultId: id,
                kind: personal ? VaultKind.personal : VaultKind.shared,
                sealedVaultKeys: {'1': entry},
              ),
            );
          } on LisoApiException catch (e) {
            if (e.code != ErrorCode.conflict || attempt > 2) rethrow;
          } finally {
            cr.wipe(vk);
          }
        }
      }
      if (d.vaultId != v.vaultId) st.vaultMap[v.vaultId] = d.vaultId;
      out[v.vaultId] = d;
      keys[v.vaultId]?.dispose();
      keys[v.vaultId] = _openTargetKey(d);
    }
    return out;
  }

  EpochKeys _openTargetKey(VaultDetail d) {
    final entry =
        d.mySealedVaultKeys['1'] ??
        (throw const LisoSecurityException('target vault has no epoch 1 key'));
    final k = liso.keys;
    final vk = d.kind == VaultKind.personal
        ? openPersonalVaultKeyEntry(
            amk: k.amk,
            vaultId: d.vaultId,
            entry: entry,
          )
        : openSharedVaultKeyEntry(
            vaultId: d.vaultId,
            epoch: 1,
            entry: entry,
            signerIdentityPublicKey: k.identityPublicKey,
            signerPqIdentityPublicKey: k.pqIdentityPublicKey,
            recipientIdentityPublicKey: k.identityPublicKey,
            recipientPqSharingPublicKey: k.pqSharingPublicKey,
            recipientPqSharingSecretKey: k.keyset.pqSharingSecretKey,
          );
    try {
      return EpochKeys(1, Uint8List.fromList(vk));
    } finally {
      cr.wipe(vk);
    }
  }

  /// Copies and verifies until the target matches the replica exactly (or fails).
  Future<void> _copyAll(
    ApiClient api,
    List<StoredVault> plan,
    MoveState st,
    Map<String, EpochKeys> keys,
    Set<String> skipFiles,
    MoveCancelToken cancel,
  ) async {
    for (var pass = 0; pass < _passes; pass++) {
      var changes = 0;
      var done = 0;
      final total = plan.fold<int>(
        0,
        (n, v) => n + liso.engine.records(v.vaultId).length,
      );
      for (final v in plan) {
        _checkCancel(cancel);
        changes += await _syncVault(
          api,
          v,
          st.vaultMap[v.vaultId] ?? v.vaultId,
          keys[v.vaultId]!,
          skipFiles,
          cancel,
          onRecords: (n) {
            done += n;
            _emit(
              MoveProgress(
                pass == 0 ? MoveStage.records : MoveStage.verify,
                done: done,
                total: total,
              ),
            );
          },
        );
      }
      st.skippedFiles = skipFiles.length;
      await _saveState(st);
      if (changes == 0) return;
    }
    throw const MoveException(
      MoveFailure.verifyFailed,
      'the copy on the target still differs after several passes',
    );
  }

  /// One reconcile pass for a vault. Returns how many writes it made (0 = verified equal).
  Future<int> _syncVault(
    ApiClient api,
    StoredVault src,
    String targetId,
    EpochKeys tk,
    Set<String> skipFiles,
    MoveCancelToken cancel, {
    required void Function(int) onRecords,
  }) async {
    // What the target holds now, decrypted.
    final remote = <String, VaultRecord>{};
    var since = 0;
    while (true) {
      final page = await api.changes(targetId, since: since);
      for (final r in page.records) {
        remote[r.recordId] = r;
      }
      since = page.nextSince;
      if (!page.hasMore) break;
    }

    final wanted = <String, RecordPayload>{};
    for (final r in liso.engine.records(src.vaultId)) {
      final p = r.payload;
      if (p == null) {
        continue; // written by a newer app; counted in the inventory
      }
      if (p is FileManifestRecord && skipFiles.contains(p.fileId)) continue;
      wanted[r.recordId] = p;
    }

    final muts = <Mutation>[];
    var bytes = 0;
    var writes = 0;
    Future<void> flush() async {
      if (muts.isEmpty) return;
      final res = await api.mutate(targetId, List.of(muts));
      for (final r in res.results) {
        if (r.status == MutationStatus.rejected) {
          throw LisoApiException(
            status: 422,
            code: null,
            wireCode: 'rejected',
            message: 'the target rejected record ${r.recordId}',
          );
        }
      }
      muts.clear();
      bytes = 0;
    }

    Future<void> add(Mutation m) async {
      final size = (m.ciphertext?.length ?? 0) + 256;
      if (muts.length >= _maxBatch || bytes + size > _maxBatchBytes) {
        await flush();
      }
      muts.add(m);
      bytes += size;
      writes++;
    }

    var processed = 0;
    for (final e in wanted.entries) {
      _checkCancel(cancel);
      if (++processed % 50 == 0) onRecords(50);
      final id = e.key;
      var payload = _forTarget(e.value);
      final cur = remote[id];
      final curPayload = (cur == null || cur.ciphertext == null)
          ? null
          : _openTarget(tk, targetId, cur);
      List<String>? fileIds;
      if (payload is FileManifestRecord) {
        final dek = _sourceDek(src.vaultId, payload);
        try {
          if (curPayload is FileManifestRecord &&
              _sameManifest(curPayload, payload) &&
              _targetDekMatches(tk, curPayload, dek) &&
              await _fileCommitted(api, targetId, payload.fileId)) {
            continue;
          }
          await _copyFile(api, src.vaultId, targetId, payload.fileId);
          payload = FileManifestRecord.fromJson({
            ...payload.toJson(),
            'sealed_dek': b64(
              cr.wrapKey(
                wrappingKey: tk.fileWrapKey,
                key: dek,
                kid: 'vk:1',
                slotType: cr.slotFileDek,
                scopeId: uuidBytes(payload.fileId),
              ),
            ),
          });
        } finally {
          cr.wipe(dek);
        }
        fileIds = [payload.fileId];
      } else if (curPayload != null &&
          VaultEngine.canonical(curPayload) == VaultEngine.canonical(payload)) {
        continue;
      }
      final rev = cur == null ? 1 : cur.rev + 1;
      final ct = sealRecord(
        tk,
        vaultId: targetId,
        recordId: id,
        recordType: payload.type,
        rev: rev,
        payload: payload,
      );
      await add(
        Mutation(
          mutationId: newUuidV7(clock: liso.clock),
          recordId: id,
          recordType: payload.type,
          expectedRev: cur?.rev ?? 0,
          keyEpoch: 1,
          ciphertext: b64(ct),
          fileIds: fileIds,
        ),
      );
    }
    for (final r in remote.values) {
      if (r.ciphertext == null || wanted.containsKey(r.recordId)) continue;
      await add(
        Mutation(
          mutationId: newUuidV7(clock: liso.clock),
          recordId: r.recordId,
          recordType: r.recordType,
          expectedRev: r.rev,
          keyEpoch: r.keyEpoch,
          delete: true,
        ),
      );
    }
    await flush();
    onRecords(processed % 50);
    return writes;
  }

  /// The payload as it is stored on the target: the settings record loses the moved notice.
  RecordPayload _forTarget(RecordPayload p) {
    if (p is SettingsRecord && p.prefs.containsKey(movedPrefKey)) {
      return SettingsRecord(
        schema: p.schema,
        generator: p.generator,
        autolockSeconds: p.autolockSeconds,
        clipboardClearSeconds: p.clipboardClearSeconds,
        prefs: Map.of(p.prefs)..remove(movedPrefKey),
        updatedAt: p.updatedAt,
      );
    }
    return p;
  }

  RecordPayload? _openTarget(EpochKeys tk, String vaultId, VaultRecord r) {
    if (r.keyEpoch != 1) return null;
    try {
      return openRecord(
        tk,
        vaultId: vaultId,
        recordId: r.recordId,
        recordType: r.recordType,
        rev: r.rev,
        blob: unb64(r.ciphertext!),
      );
    } on Object {
      return null; // rewritten below
    }
  }

  static String _manifestKey(FileManifestRecord m) =>
      jsonEncode({...m.toJson(), 'sealed_dek': ''});

  bool _sameManifest(FileManifestRecord a, FileManifestRecord b) =>
      _manifestKey(a) == _manifestKey(b);

  Uint8List _sourceDek(String vaultId, FileManifestRecord m) {
    final kid = cr.parseWrappedKeyHeader(unb64(m.sealedDek)).kid;
    final epoch = kid.startsWith('vk:') ? int.tryParse(kid.substring(3)) : null;
    if (epoch == null) throw const LisoSecurityException('bad sealed_dek kid');
    return cr.unwrapKey(
      wrappingKey: liso.keyring.epoch(vaultId, epoch).fileWrapKey,
      wrapped: unb64(m.sealedDek),
      slotType: cr.slotFileDek,
      scopeId: uuidBytes(m.fileId),
    );
  }

  bool _targetDekMatches(EpochKeys tk, FileManifestRecord m, Uint8List dek) {
    try {
      final got = cr.unwrapKey(
        wrappingKey: tk.fileWrapKey,
        wrapped: unb64(m.sealedDek),
        slotType: cr.slotFileDek,
        scopeId: uuidBytes(m.fileId),
      );
      try {
        return cr.bytesEqual(got, dek);
      } finally {
        cr.wipe(got);
      }
    } on Object {
      return false;
    }
  }

  Future<bool> _fileCommitted(
    ApiClient api,
    String vaultId,
    String fileId,
  ) async {
    try {
      final f = await api.fileInfo(vaultId, fileId);
      return f.status == FileStatus.committed;
    } on LisoApiException catch (e) {
      if (e.status == 404) return false;
      rethrow;
    }
  }

  int _bytesDone = 0;

  /// Copies one encrypted blob to the target, part by part, from this device or the old
  /// server. A file the target already committed is left alone.
  Future<void> _copyFile(
    ApiClient api,
    String srcVaultId,
    String targetVaultId,
    String fileId,
  ) async {
    if (await _fileCommitted(api, targetVaultId, fileId)) return;
    final local = await liso.store.fileBlob(srcVaultId, fileId);
    final oldApi = liso.isLocalOnly ? null : liso.api;
    final int size;
    if (local != null) {
      size = local.length;
    } else if (oldApi != null) {
      size = (await oldApi.fileInfo(srcVaultId, fileId)).size;
    } else {
      throw LisoStateException('file $fileId is not on this device');
    }
    try {
      await api.createFile(targetVaultId, fileId, size);
    } on LisoApiException catch (e) {
      if (e.code != ErrorCode.conflict) {
        rethrow; // an earlier attempt started it
      }
    }
    const part = LisoLimits.filePartBytes;
    var sent = 0;
    for (var n = 1; sent < size || (size == 0 && n == 1); n++) {
      final end = sent + part < size ? sent + part : size;
      final Uint8List chunk = local != null
          ? Uint8List.sublistView(local, sent, end)
          : await oldApi!.downloadFile(
              srcVaultId,
              fileId,
              start: sent,
              endInclusive: end - 1,
            );
      await api.uploadPart(targetVaultId, fileId, n, chunk);
      sent = end;
      _bytesDone += chunk.length;
      _emit(MoveProgress(MoveStage.files, bytesDone: _bytesDone));
      if (size == 0) break;
    }
    await api.completeFile(targetVaultId, fileId);
  }

  /// Writes the encrypted notice to the old server and, when it supports it, the signed
  /// server-side notice that freezes the old copy.
  Future<void> _writeNotice(
    String targetUrl,
    MoveState st,
    List<StoredVault> plan,
    bool allowUnreachable,
  ) async {
    final moved = plan.map((v) => v.vaultId).toSet();
    final notice = MovedNotice(
      toServer: targetUrl,
      movedAt: liso.clock.nowMs(),
      fromDevice: liso.account?.deviceName,
      vaultMap: Map.of(st.vaultMap),
      dropped: [
        for (final v in liso.engine.vaults)
          if (!moved.contains(v.vaultId)) v.vaultId,
      ],
    );
    await liso.store.putMeta(noticeKey, jsonEncode(notice.toJson()));
    try {
      final api = liso.requireApi;
      final meta = await api.meta();
      final serverNotices = meta.capabilities.movedNotice == true;
      // A retry after the old server already froze the account: its writes are refused, and
      // the account's other devices learn the move from the server's signed notice instead.
      final frozen =
          serverNotices &&
          (await api.getAccountMoved()).moved?.toServer == targetUrl;
      if (!frozen) {
        await _putSettingsPref(notice.toJson());
        await liso.syncNow();
        if (serverNotices) {
          await _postServerNotice(api, targetUrl, notice.movedAt);
        }
      }
      await _syncSource();
    } on Object {
      if (!allowUnreachable) rethrow;
    }
  }

  /// Syncs with the old server. Once that server froze the account it refuses writes with
  /// `account_moved`; pulling still works, and unsent local edits are caught by the next
  /// reconcile pass straight from the replica.
  Future<void> _syncSource() async {
    try {
      await liso.syncNow();
    } on LisoApiException catch (e) {
      if (e.wireCode != 'account_moved') rethrow;
    }
  }

  Future<void> _postServerNotice(ApiClient api, String to, int movedAt) async {
    final k = liso.keys;
    final ch = await api.challenge();
    final stmt = AccountMovedStatement(
      challenge: ch.challenge,
      accountId: liso.accountId,
      toServer: to,
      movedAt: movedAt,
    );
    final msg = signingBytes(SignaturePurpose.accountMoved, stmt.toJson());
    await api.accountMoved(
      AccountMovedRequest(
        challenge: ch.challenge,
        toServer: to,
        movedAt: movedAt,
        signature: b64(cr.signDetached(msg, k.keyset.identitySecretKey)),
        pqSignature: b64(
          cr.mldsa65Sign(
            msg,
            k.keyset.pqIdentitySecretKey,
            publicKey: k.pqIdentityPublicKey,
          ),
        ),
      ),
    );
  }

  Future<void> _putSettingsPref(Object? value) async {
    final e = liso.engine;
    final cur = e
        .get(liso.personalVaultId, LisoSingletonRecordIds.settings)
        ?.payload;
    final s = cur is SettingsRecord ? cur : null;
    final prefs = Map<String, Object?>.from(s?.prefs ?? const {});
    if (value == null) {
      if (!prefs.containsKey(movedPrefKey)) return;
      prefs.remove(movedPrefKey);
    } else {
      prefs[movedPrefKey] = value;
    }
    await e.put(
      liso.personalVaultId,
      SettingsRecord(
        schema: LisoRecordSchemas.settings,
        generator:
            s?.generator ??
            const GeneratorSettings(
              mode: GeneratorMode.password,
              length: 20,
              uppercase: true,
              lowercase: true,
              digits: true,
              symbols: true,
              avoidAmbiguous: true,
              words: 5,
              separator: '-',
            ),
        autolockSeconds: s?.autolockSeconds ?? 300,
        clipboardClearSeconds: s?.clipboardClearSeconds ?? 30,
        prefs: prefs,
        updatedAt: liso.clock.nowMs(),
      ),
    );
  }

  /// Inside the switch transaction: drops the old replica (keeping cached file blobs of vaults
  /// that keep their id) and installs the target vaults with empty cursors, so the first sync
  /// pulls everything from the target.
  Future<void> _resetReplica(
    LocalStore store,
    Map<String, VaultDetail> targetVaults,
    Map<String, String> vaultMap,
  ) async {
    for (final v in await store.vaults()) {
      final next = vaultMap[v.vaultId] ?? v.vaultId;
      if (next != v.vaultId || !targetVaults.containsKey(next)) {
        await store.deleteVault(v.vaultId);
        continue;
      }
      for (final m in await store.pendingMutations(v.vaultId)) {
        await store.deletePendingMutation(v.vaultId, m.recordId);
      }
      for (final r in await store.records(v.vaultId)) {
        await store.deleteRecord(v.vaultId, r.recordId);
      }
    }
    for (final d in targetVaults.values) {
      await store.putVault(storedVaultFromDetail(d));
    }
  }

  // ------------------------------------------------------------------ cancel

  /// Cancels an unfinished move: deletes the account copy on the target. Nothing changes on
  /// this device.
  Future<void> cancel() async {
    final st = await state();
    if (st == null || st.isDone) return;
    final api = ApiClient(
      serverUrl: Uri.parse(st.target),
      httpClient: liso.config.httpClient,
      clientVersion: liso.config.clientVersion,
    );
    final s = await liso.moveSession(api);
    try {
      await _deleteAccountOn(api);
    } on LisoApiException catch (e) {
      // Never registered there, or already gone.
      if (e.status != 401 && e.status != 404) rethrow;
    } finally {
      s.dispose();
      api.close();
    }
    await _saveState(null);
    await liso.store.putMeta(noticeKey, null);
  }

  Future<AccountDeleteResponse> _deleteAccountOn(
    ApiClient api, {
    bool deleteOwnedSharedVaults = false,
  }) async {
    final k = liso.keys;
    final ch = await api.challenge();
    final st = AccountDeleteStatement(
      challenge: ch.challenge,
      accountId: liso.accountId,
    );
    final msg = signingBytes(SignaturePurpose.accountDelete, st.toJson());
    return api.deleteAccount(
      AccountDeleteRequest(
        challenge: ch.challenge,
        signature: b64(cr.signDetached(msg, k.keyset.identitySecretKey)),
        pqSignature: b64(
          cr.mldsa65Sign(
            msg,
            k.keyset.pqIdentitySecretKey,
            publicKey: k.pqIdentityPublicKey,
          ),
        ),
        deleteOwnedSharedVaults: deleteOwnedSharedVaults ? true : null,
      ),
    );
  }

  // ------------------------------------------------------------------ remove old copy

  /// Deletes the account on the old server after a finished move. Devices that have not
  /// switched are signed out there (they still find the notice when the server supports it).
  /// Throws `owner_transfer_required` while shared vaults with other members remain, unless
  /// [deleteOwnedSharedVaults].
  Future<AccountDeleteResponse> removeOldCopy({
    bool deleteOwnedSharedVaults = false,
  }) async {
    final st = await state();
    final source = st?.sourceUrl;
    if (st == null || !st.isDone || source == null) {
      throw const MoveException(
        MoveFailure.nothingToDo,
        'no old copy to remove',
      );
    }
    final api = ApiClient(
      serverUrl: Uri.parse(source),
      httpClient: liso.config.httpClient,
      clientVersion: liso.config.clientVersion,
    );
    final s = await liso.moveSession(api);
    try {
      final res = await _deleteAccountOn(
        api,
        deleteOwnedSharedVaults: deleteOwnedSharedVaults,
      );
      await _saveState(null);
      return res;
    } finally {
      s.dispose();
      api.close();
    }
  }

  /// This account's devices and whether each has switched to the new server (matched by
  /// device id).
  Future<List<DeviceInfo>> targetDevices() async =>
      (await liso.requireApi.devices())
          .where((d) => d.revokedAt == null)
          .toList();

  /// Devices still enrolled on the old server only. Null when it cannot be reached.
  Future<List<DeviceInfo>?> devicesLeftBehind() async {
    final st = await state();
    final source = st?.sourceUrl;
    if (st == null || !st.isDone || source == null) return const [];
    final api = ApiClient(
      serverUrl: Uri.parse(source),
      httpClient: liso.config.httpClient,
      clientVersion: liso.config.clientVersion,
    );
    final s = await liso.moveSession(api);
    try {
      final onTarget = {for (final d in await targetDevices()) d.deviceId};
      return [
        for (final d in await api.devices())
          if (d.revokedAt == null && !onTarget.contains(d.deviceId)) d,
      ];
    } on LisoNetworkException {
      return null;
    } on LisoApiException {
      return null;
    } finally {
      s.dispose();
      api.close();
    }
  }

  // ------------------------------------------------------------------ follow

  /// The notice this device knows about (persisted, or in the synced settings record), or null.
  Future<MovedNotice?> knownNotice() async {
    final acc = liso.account;
    if (acc == null) return null;
    MovedNotice? n;
    final raw = await liso.store.getMeta(noticeKey);
    if (raw != null) {
      try {
        n = MovedNotice.fromJson(jsonDecode(raw) as Map<String, Object?>);
      } on Object {
        n = null;
      }
    }
    n ??= _noticeFromSettings();
    if (n == null ||
        n.toServer == acc.serverUrl ||
        !isAllowedMoveTarget(n.toServer)) {
      return null;
    }
    return n;
  }

  /// The notice in the synced settings record, when this device is unlocked.
  MovedNotice? noticeFromSettings() {
    final n = _noticeFromSettings();
    if (n == null ||
        n.toServer == liso.account?.serverUrl ||
        !isAllowedMoveTarget(n.toServer)) {
      return null;
    }
    return n;
  }

  MovedNotice? _noticeFromSettings() {
    if (!liso.isUnlocked || liso.account?.personalVaultId.isEmpty != false) {
      return null;
    }
    final p = liso.engine
        .get(liso.personalVaultId, LisoSingletonRecordIds.settings)
        ?.payload;
    if (p is! SettingsRecord) return null;
    final v = p.prefs[movedPrefKey];
    if (v is! Map) return null;
    try {
      return MovedNotice.fromJson(Map<String, Object?>.from(v));
    } on Object {
      return null;
    }
  }

  /// Reads a server's `account_moved` refusal and remembers its notice after checking the
  /// account's identity signatures over it. Returns the notice, or null.
  Future<MovedNotice?> noticeFromError(Object error) async {
    if (error is! LisoApiException || error.wireCode != 'account_moved') {
      return null;
    }
    final d = error.details;
    final raw = d is Map ? d['notice'] : null;
    if (raw is! Map) return null;
    return _acceptServerNotice(
      AccountMovedNotice.fromJson(Map<String, Object?>.from(raw)),
    );
  }

  /// Asks the current server whether it holds a moved notice for this account.
  Future<MovedNotice?> fetchServerNotice() async {
    final api = liso.api;
    if (api == null) return null;
    final r = await api.getAccountMoved();
    final m = r.moved;
    return m == null ? null : _acceptServerNotice(m);
  }

  Future<MovedNotice?> _acceptServerNotice(AccountMovedNotice n) async {
    final acc = liso.account;
    if (acc == null || n.accountId != acc.accountId) return null;
    final stmt = AccountMovedStatement(
      challenge: n.challenge,
      accountId: n.accountId,
      toServer: n.toServer,
      movedAt: n.movedAt,
    );
    final msg = signingBytes(SignaturePurpose.accountMoved, stmt.toJson());
    final ok =
        cr.verifyDetached(
          unb64(n.signature),
          msg,
          unb64(acc.info.identityPubkey),
        ) &&
        cr.mldsa65Verify(
          unb64(n.pqSignature),
          msg,
          unb64(acc.info.pqIdentityPubkey),
        );
    if (!ok || !isAllowedMoveTarget(n.toServer)) return null;
    final existing = await knownNotice();
    final notice = existing != null && existing.toServer == n.toServer
        ? existing
        : MovedNotice(toServer: n.toServer, movedAt: n.movedAt);
    await liso.store.putMeta(noticeKey, jsonEncode(notice.toJson()));
    return notice;
  }

  /// Switches this device to where its account moved: enrolls it there with its existing
  /// device key, swaps the replica for the new server's copy, and re-applies changes this
  /// device made that the old server never acknowledged. Needs the account unlocked.
  Future<void> follow([MovedNotice? notice]) async {
    final n = notice ?? await knownNotice();
    if (n == null) {
      throw const MoveException(MoveFailure.nothingToDo, 'no move to follow');
    }
    if (!isAllowedMoveTarget(n.toServer)) {
      throw ArgumentError.value(n.toServer, 'toServer', 'must use https');
    }
    final acc = liso.account!;
    final source = acc.serverUrl;
    // Unsent local edits, decrypted in memory only.
    final late = <(String, RecordPayload)>[];
    for (final v in liso.engine.vaults) {
      final to = n.vaultMap[v.vaultId] ?? v.vaultId;
      if (n.dropped.contains(v.vaultId)) continue;
      for (final r in liso.engine.records(v.vaultId)) {
        // Unsent edits, and edits the old server took after the move (a device whose access
        // token predates the freeze can still write there for a few minutes).
        if (r.payload != null && (r.dirty || r.updatedAt > n.movedAt)) {
          late.add((to, r.payload!));
        }
      }
    }
    final api = ApiClient(
      serverUrl: Uri.parse(n.toServer),
      httpClient: liso.config.httpClient,
      clientVersion: liso.config.clientVersion,
    );
    final s = await liso.moveSession(api);
    try {
      try {
        await s.token(forceRefresh: true);
      } on LisoApiException catch (e) {
        if (e.status != 401 && e.status != 403 && e.status != 404) rethrow;
        s.adopt(
          (await api.enrollDevice(await liso.moveEnrollRequest())).session,
        );
      }
      final info = await api.account();
      final details = <String, VaultDetail>{};
      for (final v in await api.vaults()) {
        if (v.status != MemberStatus.active) continue;
        details[v.vaultId] = await api.vault(v.vaultId);
      }
      final personal = details.values
          .where(
            (d) => d.kind == VaultKind.personal && d.myRole == VaultRole.owner,
          )
          .map((d) => d.vaultId)
          .toList();
      final pv = n.vaultMap[acc.personalVaultId] ?? acc.personalVaultId;
      await liso.moveRehome(
        serverUrl: api.serverUrl.toString(),
        info: info,
        personalVaultId: details.containsKey(pv)
            ? pv
            : (personal.isEmpty ? acc.personalVaultId : personal.first),
        prepare: (store) => _resetReplica(store, details, n.vaultMap),
      );
    } finally {
      s.dispose();
      api.close();
    }
    await _saveState(
      MoveState(
        target: liso.account!.serverUrl!,
        sourceUrl: source,
        phase: MoveState.done,
        startedAt: n.movedAt,
        finishedAt: liso.clock.nowMs(),
      ),
    );
    await liso.store.putMeta(noticeKey, null);
    try {
      await liso.syncNow();
    } on Object {
      // offline: the edits below queue locally and merge when the first sync runs
    }
    for (final (vaultId, p) in late) {
      if (liso.engine.vaultOrNull(vaultId) == null) continue;
      // The new server's settings win; file keys were re-wrapped for the new vault key.
      if (p is SettingsRecord || p is FileManifestRecord) continue;
      final rid = recordIdOf(p);
      if (rid == null) continue;
      final cur = liso.engine.get(vaultId, rid)?.payload;
      if (cur != null &&
          VaultEngine.canonical(cur) == VaultEngine.canonical(p)) {
        continue;
      }
      await liso.engine.put(vaultId, p);
    }
  }

  Future<void> dispose() => _progress.close();
}
