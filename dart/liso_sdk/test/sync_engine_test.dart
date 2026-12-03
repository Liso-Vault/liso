// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

/// In-memory stand-in for the vault endpoints of the sync server (same mutation rules).
class FakeVaultApi extends ApiClient {
  FakeVaultApi(this.amk, this.accountId)
    : super(serverUrl: Uri.parse('http://fake'));

  final Uint8List amk;
  final String accountId;
  final Map<String, Map<String, VaultRecord>> records = {};
  final Map<String, int> seq = {};
  final Map<String, int> epoch = {};
  final Map<String, Map<String, String>> sealed = {};
  final Map<String, MutationResult> _replay = {};
  int mutateCalls = 0;
  bool dropNextResponse = false;
  int? fakeCurrentSeq;
  Set<String> forbidRecords = {};

  void addVault(String vaultId, Uint8List vk) {
    records[vaultId] = {};
    seq[vaultId] = 0;
    epoch[vaultId] = 1;
    sealed[vaultId] = {
      '1': personalVaultKeyEntry(amk: amk, vaultId: vaultId, vaultKey: vk),
    };
  }

  void rotate(String vaultId, Uint8List vk) {
    final e = epoch[vaultId]! + 1;
    epoch[vaultId] = e;
    sealed[vaultId]!['$e'] = personalVaultKeyEntry(
      amk: amk,
      vaultId: vaultId,
      vaultKey: vk,
    );
  }

  @override
  Future<List<VaultSummary>> vaults() async => [
    for (final id in records.keys)
      VaultSummary(
        vaultId: id,
        kind: VaultKind.personal,
        role: VaultRole.owner,
        status: MemberStatus.active,
        updatedAt: 0,
      ),
  ];

  @override
  Future<VaultDetail> vault(String vaultId) async => VaultDetail(
    vaultId: vaultId,
    kind: VaultKind.personal,
    ownerAccountId: accountId,
    currentEpoch: epoch[vaultId]!,
    seq: seq[vaultId]!,
    myRole: VaultRole.owner,
    mySealedVaultKeys: Map.of(sealed[vaultId]!),
    createdAt: 0,
  );

  @override
  Future<MutationBatchResponse> mutate(
    String vaultId,
    List<Mutation> mutations,
  ) async {
    mutateCalls++;
    expect(
      mutations.length,
      lessThanOrEqualTo(LisoLimits.maxMutationsPerBatch),
    );
    final out = <MutationResult>[];
    for (final m in mutations) {
      final prev = _replay[m.mutationId];
      if (prev != null) {
        out.add(
          MutationResult(
            mutationId: prev.mutationId,
            recordId: prev.recordId,
            status: prev.status,
            record: prev.record,
            error: prev.error,
            replayed: true,
          ),
        );
        continue;
      }
      final cur = records[vaultId]![m.recordId];
      MutationResult r;
      if (forbidRecords.contains(m.recordId)) {
        r = MutationResult(
          mutationId: m.mutationId,
          recordId: m.recordId,
          status: MutationStatus.rejected,
          record: null,
          error: ErrorCode.forbidden,
          replayed: false,
        );
      } else if (m.keyEpoch != epoch[vaultId] && m.delete != true) {
        r = MutationResult(
          mutationId: m.mutationId,
          recordId: m.recordId,
          status: MutationStatus.rejected,
          record: null,
          error: ErrorCode.staleKeyEpoch,
          replayed: false,
        );
      } else if (m.expectedRev != (cur?.rev ?? 0) ||
          (m.delete == true && cur?.deletedAt != null)) {
        r = MutationResult(
          mutationId: m.mutationId,
          recordId: m.recordId,
          status: MutationStatus.conflict,
          record: cur,
          error: ErrorCode.revConflict,
          replayed: false,
        );
      } else {
        final s = seq[vaultId] = seq[vaultId]! + 1;
        final rec = VaultRecord(
          recordId: m.recordId,
          recordType: m.recordType,
          rev: (cur?.rev ?? 0) + 1,
          seq: s,
          keyEpoch: m.keyEpoch,
          ciphertext: m.delete == true ? null : m.ciphertext,
          updatedByDevice: 'dev',
          updatedAt: s,
          deletedAt: m.delete == true ? s : null,
        );
        records[vaultId]![m.recordId] = rec;
        r = MutationResult(
          mutationId: m.mutationId,
          recordId: m.recordId,
          status: MutationStatus.applied,
          record: rec,
          error: null,
          replayed: false,
        );
      }
      _replay[m.mutationId] = r;
      out.add(r);
    }
    if (dropNextResponse) {
      dropNextResponse = false;
      throw const LisoNetworkException('response lost');
    }
    return MutationBatchResponse(
      vaultId: vaultId,
      seq: seq[vaultId]!,
      results: out,
    );
  }

  @override
  Future<ChangesResponse> changes(
    String vaultId, {
    required int since,
    int limit = 500,
  }) async {
    final all = records[vaultId]!.values.where((r) => r.seq > since).toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    final page = all.take(limit).toList();
    final cur = fakeCurrentSeq ?? seq[vaultId]!;
    return ChangesResponse(
      vaultId: vaultId,
      records: page,
      nextSince: page.isEmpty ? since : page.last.seq,
      hasMore: all.length > page.length,
      currentSeq: cur,
      currentEpoch: epoch[vaultId]!,
    );
  }
}

class _FailingVaultApi extends FakeVaultApi {
  _FailingVaultApi(super.amk, super.accountId);

  @override
  Future<List<VaultSummary>> vaults() async =>
      throw const LisoNetworkException('offline');
}

class Device {
  Device(this.api, AccountKeys keys, this.id)
    : store = MemoryLocalStore(),
      ring = KeyRing(keys) {
    engine = VaultEngine(store: store, keys: ring, deviceId: id);
    sync = SyncEngine(
      api: api,
      engine: engine,
      store: store,
      accountId: api.accountId,
      deviceId: id,
      flushDelay: const Duration(milliseconds: 10),
    );
    sync.events.listen(events.add);
  }

  final FakeVaultApi api;
  final String id;
  final MemoryLocalStore store;
  final KeyRing ring;
  late final VaultEngine engine;
  late final SyncEngine sync;
  final List<SyncEvent> events = [];

  ItemRecord item(String v, String id) =>
      engine.get(v, id)!.payload! as ItemRecord;
}

ItemRecord newItem(
  String id, {
  String title = 't',
  String user = 'u',
  String pw = 'p',
}) => ItemRecord(
  schema: 1,
  id: id,
  template: const ItemTemplateRef(
    packId: 'dev.liso.core-vault',
    templateId: 'liso.login',
    templateVersion: 1,
  ),
  title: title,
  fields: [
    makeField(type: 'textField', id: 'username', value: user),
    makeField(type: 'password', id: 'password', sensitive: true, value: pw),
  ],
  urls: const [],
  appIds: const [],
  tags: const [],
  folderId: null,
  favorite: false,
  protected: false,
  trashedAt: null,
  notes: '',
  attachments: const [],
  passwordHistory: const [],
  createdAt: 1,
  updatedAt: 1,
);

ItemRecord withField(ItemRecord i, String field, String value, {int? at}) =>
    patchItem(i, {
      'fields': [
        for (final f in i.fields)
          (f.id == field ? withFieldValue(f, value) : f).toJson(),
      ],
      'updated_at': at ?? i.updatedAt + 1,
    });

void main() {
  setUpAll(cr.ready);

  late FakeVaultApi api;
  late Device d1;
  late Device d2;
  late String v;

  AccountKeys keysCopy(Uint8List amk, cr.AccountKeyset ks, String accountId) =>
      AccountKeys(
        accountId: accountId,
        amk: Uint8List.fromList(amk),
        keyset: cr.decodeAccountKeyset(cr.encodeAccountKeyset(ks)),
      );

  setUp(() async {
    final amk = cr.generateKey();
    final ks = cr.generateAccountKeyset();
    final accountId = newUuidV7();
    api = FakeVaultApi(amk, accountId);
    v = newUuidV7();
    api.addVault(v, cr.generateKey());
    d1 = Device(api, keysCopy(amk, ks, accountId), 'd1');
    d2 = Device(api, keysCopy(amk, ks, accountId), 'd2');
    await d1.sync.syncAll();
    await d2.sync.syncAll();
  });

  test('flush and catch-up move records between devices', () async {
    await d1.engine.put(
      v,
      newItem('00000000-0000-7000-8000-000000000001', title: 'hello'),
    );
    expect(
      d1.engine.get(v, '00000000-0000-7000-8000-000000000001')!.dirty,
      isTrue,
    );
    await d1.sync.syncAll();
    expect(
      d1.engine.get(v, '00000000-0000-7000-8000-000000000001')!.dirty,
      isFalse,
    );
    await d2.sync.syncAll();
    expect(d2.item(v, '00000000-0000-7000-8000-000000000001').title, 'hello');
    expect(d2.events.whereType<SyncVaultSynced>(), isNotEmpty);
  });

  test(
    'a lost response is retried with the same mutation_id (idempotent)',
    () async {
      const id = '00000000-0000-7000-8000-000000000002';
      await d1.engine.put(v, newItem(id));
      api.dropNextResponse = true;
      await d1.sync.syncAllSafe();
      await pumpEventQueue();
      expect(d1.events.whereType<SyncError>(), isNotEmpty);
      expect((await d1.store.pendingMutations(v)), hasLength(1));
      await d1.sync.syncAll();
      expect(api.records[v]![id]!.rev, 1); // applied once
      expect(d1.engine.get(v, id)!.dirty, isFalse);
      expect(await d1.store.pendingMutations(v), isEmpty);
      await d1.sync.stop();
    },
  );

  test(
    'concurrent edits merge per field; same field keeps a conflict',
    () async {
      const id = '00000000-0000-7000-8000-000000000003';
      await d1.engine.put(v, newItem(id));
      await d1.sync.syncAll();
      await d2.sync.syncAll();
      await d1.engine.put(
        v,
        withField(
          patchItem(d1.item(v, id), {'title': 'from d1'}),
          'password',
          'p1',
        ),
      );
      await d2.engine.put(
        v,
        withField(
          withField(d2.item(v, id), 'username', 'u2'),
          'password',
          'p2',
        ),
      );
      await d1.sync.syncAll();
      await d2.sync.syncAll();
      await d1.sync.syncAll();
      for (final d in [d1, d2]) {
        final i = d.item(v, id);
        expect(i.title, 'from d1');
        expect(
          fieldValue(i.fields.firstWhere((f) => f.id == 'username')),
          'u2',
        );
        expect(i.conflicts!.single.path, ['fields', 'password', 'value']);
        expect(d.engine.get(v, id)!.dirty, isFalse);
      }
      expect(d2.events.whereType<SyncRecordMerged>(), isNotEmpty);
    },
  );

  test(
    'delete loses to a concurrent edit; edit-free delete propagates',
    () async {
      const a = '00000000-0000-7000-8000-00000000000a';
      const b = '00000000-0000-7000-8000-00000000000b';
      await d1.engine.put(v, newItem(a));
      await d1.engine.put(v, newItem(b));
      await d1.sync.syncAll();
      await d2.sync.syncAll();
      await d1.engine.delete(v, a);
      await d2.engine.put(
        v,
        patchItem(d2.item(v, a), {'title': 'kept', 'updated_at': 9}),
      );
      await d1.engine.delete(v, b);
      await d1.sync.syncAll();
      await d2.sync.syncAll();
      await d1.sync.syncAll();
      expect(d1.item(v, a).title, 'kept');
      expect(d2.engine.get(v, b)?.payload, isNull);
      // never-synced records are dropped locally without a mutation
      await d1.engine.put(v, newItem('00000000-0000-7000-8000-00000000000c'));
      await d1.engine.delete(v, '00000000-0000-7000-8000-00000000000c');
      expect(await d1.store.dirtyRecords(v), isEmpty);
    },
  );

  test(
    'stale key epoch: refresh, re-encrypt under the new epoch, resend',
    () async {
      const id = '00000000-0000-7000-8000-000000000004';
      api.rotate(v, cr.generateKey());
      await d1.engine.put(v, newItem(id));
      await d1.sync.syncAll();
      expect(api.records[v]![id]!.keyEpoch, 2);
      expect(d1.engine.vault(v).currentEpoch, 2);
      await d2.sync.syncAll();
      expect(d2.item(v, id).id, id);
    },
  );

  test('rejected mutation is reverted and reported', () async {
    const id = '00000000-0000-7000-8000-000000000005';
    api.forbidRecords = {id};
    await d1.engine.put(v, newItem(id));
    await d1.sync.syncAll();
    await pumpEventQueue();
    expect(d1.engine.get(v, id), isNull);
    expect(
      d1.events.whereType<SyncMutationRejected>().single.code,
      'forbidden',
    );
  });

  test(
    'rollback: server seq below what was seen is reported, not applied',
    () async {
      await d1.engine.put(v, newItem('00000000-0000-7000-8000-000000000006'));
      await d1.sync.syncAll();
      api.fakeCurrentSeq = 0;
      await d1.sync.syncAll();
      await pumpEventQueue();
      expect(d1.events.whereType<SyncRollbackDetected>(), isNotEmpty);
    },
  );

  test('more than 100 dirty records go out in several batches', () async {
    for (var i = 0; i < 230; i++) {
      await d1.engine.put(v, newItem(newUuidV7()));
    }
    final before = api.mutateCalls;
    await d1.sync.syncAll();
    expect(api.mutateCalls - before, 3);
    expect(await d1.store.dirtyRecords(v), isEmpty);
    await d2.sync.syncAll();
    expect(d2.engine.payloads<ItemRecord>(v), hasLength(230));
  });

  test(
    'stop() leaves no retry or flush timer behind (a CLI process can exit)',
    () async {
      final timers = <Timer>[];
      final failing = _FailingVaultApi(api.amk, api.accountId);
      final d = Device(
        failing,
        keysCopy(api.amk, cr.generateAccountKeyset(), api.accountId),
        'd3',
      );
      await runZoned(
        () async {
          await d.sync.start(connectSocket: false); // fails, schedules a retry
          await Future<void>.delayed(Duration.zero);
          expect(d.events.whereType<SyncError>(), isNotEmpty);
          await d.engine.upsertVault(
            StoredVault(
              vaultId: v,
              kind: VaultKind.personal.wire,
              role: VaultRole.owner.wire,
              ownerAccountId: api.accountId,
              currentEpoch: 1,
              sealedKeys: Map.of(api.sealed[v]!),
            ),
          );
          await d.engine.put(
            v,
            newItem('00000000-0000-7000-8000-000000000008'),
          );
          expect(timers.where((t) => t.isActive), isNotEmpty);
          await d.sync.dispose();
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, f) {
            final t = parent.createTimer(zone, duration, f);
            timers.add(t);
            return t;
          },
          createPeriodicTimer: (self, parent, zone, period, f) {
            final t = parent.createPeriodicTimer(zone, period, f);
            timers.add(t);
            return t;
          },
        ),
      );
      expect(timers.where((t) => t.isActive), isEmpty);
    },
  );

  test('debounced flush after local writes', () async {
    await d1.sync.start(connectSocket: false);
    await d1.engine.put(v, newItem('00000000-0000-7000-8000-000000000007'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(
      api.records[v]!.containsKey('00000000-0000-7000-8000-000000000007'),
      isTrue,
    );
    await d1.sync.stop();
  });
}
