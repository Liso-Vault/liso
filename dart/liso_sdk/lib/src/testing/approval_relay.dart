// SPDX-License-Identifier: Apache-2.0
// In-memory stand-ins for testing agent approvals without a server: a relay that keeps
// approvals like `server/sync` does (first answer wins, long-poll, cancel), an [ApiClient] per
// device, enrolled test devices and an [AgentApprovalHost]. Not for production use.
import 'dart:async';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../core/ids.dart';
import '../features/approvals.dart';
import '../transport/api_client.dart';

/// An account for approval tests: random AMK and hybrid identity keys.
class TestApprovalAccount {
  TestApprovalAccount._(
    this.accountId,
    this.amk,
    this.identity,
    this.pqIdentity,
  );

  factory TestApprovalAccount.create() => TestApprovalAccount._(
    newUuidV7(),
    cr.randomBytes(32),
    cr.signingKeyPairFromSeed(cr.randomBytes(32)),
    cr.mldsa65KeyPairFromSeed(cr.randomBytes(32)),
  );

  final String accountId;
  final Uint8List amk;
  final cr.SigningKeyPair identity;
  final cr.MlDsa65KeyPair pqIdentity;

  /// The account's settings-record prefs (shared by every device, as after a sync).
  final Map<String, Object?> prefs = {};

  /// Enrolls a device: device keys plus a statement signed with the identity keys (or with
  /// [signer]'s keys, to make a forged enrollment).
  TestApprovalDevice enroll({
    DevicePlatform platform = DevicePlatform.ios,
    String? name,
    TestApprovalAccount? signer,
  }) {
    final id = newUuidV7();
    final kp = cr.signingKeyPairFromSeed(cr.randomBytes(32));
    final pq = cr.mldsa65KeyPairFromSeed(cr.randomBytes(32));
    final statement = DeviceStatement(
      accountId: accountId,
      deviceId: id,
      devicePubkey: b64(kp.publicKey),
      pqDevicePubkey: b64(pq.publicKey),
      platform: platform,
      createdAt: 1,
      nameValue: name,
    );
    final by = signer ?? this;
    final msg = signingBytes(SignaturePurpose.deviceEnroll, statement.toJson());
    final info = DeviceInfo(
      deviceId: id,
      devicePubkey: b64(kp.publicKey),
      pqDevicePubkey: b64(pq.publicKey),
      platform: platform,
      nameValue: name,
      createdAt: 1,
      lastSeenAt: null,
      revokedAt: null,
      statement: statement,
      identitySignature: b64(cr.signDetached(msg, by.identity.secretKey)),
      pqIdentitySignature: b64(
        cr.mldsa65Sign(
          msg,
          by.pqIdentity.secretKey,
          publicKey: by.pqIdentity.publicKey,
        ),
      ),
    );
    return TestApprovalDevice(this, info, kp, pq);
  }
}

/// An enrolled device with its keys.
class TestApprovalDevice {
  TestApprovalDevice(this.account, this.info, this.keys, this.pqKeys);

  final TestApprovalAccount account;
  DeviceInfo info;
  final cr.SigningKeyPair keys;
  final cr.MlDsa65KeyPair pqKeys;

  String get deviceId => info.deviceId;

  /// Changes the server-controlled top-level `name` and `platform` of the listed [info], not
  /// the signed statement (a hostile server relabelling a device).
  void relabelOnServer(String? name, {DevicePlatform? platform}) {
    final i = info;
    info = DeviceInfo(
      deviceId: i.deviceId,
      devicePubkey: i.devicePubkey,
      pqDevicePubkey: i.pqDevicePubkey,
      platform: platform ?? i.platform,
      nameValue: name,
      createdAt: i.createdAt,
      lastSeenAt: i.lastSeenAt,
      revokedAt: i.revokedAt,
      statement: i.statement,
      identitySignature: i.identitySignature,
      pqIdentitySignature: i.pqIdentitySignature,
    );
  }

  /// Marks the device revoked in its listed [info].
  void revoke([int at = 2]) {
    final i = info;
    info = DeviceInfo(
      deviceId: i.deviceId,
      devicePubkey: i.devicePubkey,
      pqDevicePubkey: i.pqDevicePubkey,
      platform: i.platform,
      nameValue: i.nameValue,
      createdAt: i.createdAt,
      lastSeenAt: i.lastSeenAt,
      revokedAt: at,
      statement: i.statement,
      identitySignature: i.identitySignature,
      pqIdentitySignature: i.pqIdentitySignature,
    );
  }
}

class _Row {
  _Row(this.req, this.requester, this.createdAt);
  final ApprovalCreateRequest req;
  final String requester;
  final int createdAt;
  ApprovalState state = ApprovalState.pending;
  ApprovalAnswerRequest? answer;
  final changed = StreamController<void>.broadcast();

  ApprovalInfo info() => ApprovalInfo(
    approvalId: req.approvalId,
    ciphertext: state == ApprovalState.pending ? req.ciphertext : null,
    nonce: state == ApprovalState.pending ? req.nonce : null,
    requesterDeviceId: requester,
    expiresAt: req.expiresAt,
    state: state,
    createdAt: createdAt,
    answer: answer,
  );
}

/// Server-side approval state shared by every [FakeApprovalApi].
class FakeApprovalRelay {
  FakeApprovalRelay({
    this.agentApprovals = true,
    this.maxWait = const Duration(milliseconds: 200),
  });

  /// `capabilities.agent_approvals` in `GET /v1/meta`.
  bool agentApprovals;

  /// Longest real wait for one long-poll (tests keep it short).
  Duration maxWait;

  final Map<String, _Row> _rows = {};
  final List<TestApprovalDevice> devices = [];

  /// Push registrations by device id.
  final Map<String, PushRegistrationRequest> push = {};

  /// Every call, as `METHOD path`.
  final List<String> calls = [];

  final _created = StreamController<String>.broadcast(sync: true);

  /// The id of each request as it is created (what `approval_requested` announces).
  Stream<String> get created => _created.stream;

  /// When set, an answer call throws what it returns (null: answer normally), before the
  /// request changes. Simulates a network or server failure.
  Object? Function(String approvalId)? answerFault;

  /// When set, `POST /v1/approvals` throws what it returns (null: create normally). Simulates
  /// a rate limit or a server error.
  Object? Function()? createFault;

  /// Replaces the answer the requester sees (simulates a hostile server).
  ApprovalAnswerRequest Function(ApprovalAnswerRequest a)? tamperAnswer;

  ApprovalState? stateOf(String approvalId) => _rows[approvalId]?.state;
  int get pending =>
      _rows.values.where((r) => r.state == ApprovalState.pending).length;

  /// Answers [approvalId] without any checks (a forged or replayed answer).
  void forceAnswer(String approvalId, ApprovalAnswerRequest a) {
    final r = _rows[approvalId]!;
    r
      ..answer = a
      ..state = ApprovalState.answered
      ..changed.add(null);
  }

  /// An [ApiClient] that acts as [deviceId].
  FakeApprovalApi apiFor(String deviceId) => FakeApprovalApi(this, deviceId);
}

/// [ApiClient] backed by a [FakeApprovalRelay]; only the approval, device and meta calls work.
class FakeApprovalApi extends ApiClient {
  FakeApprovalApi(this.relay, this.deviceId)
    : super(serverUrl: Uri.parse('https://relay.test'));

  final FakeApprovalRelay relay;
  final String deviceId;

  static LisoApiException _err(int status, ErrorCode code) => LisoApiException(
    status: status,
    code: code,
    wireCode: code.wire,
    message: code.wire,
  );

  @override
  Future<MetaResponse> meta() async {
    relay.calls.add('GET /v1/meta');
    return MetaResponse(
      serverVersion: '2.0.0',
      minClientVersion: '2.0.0',
      capabilities: Capabilities(
        files: true,
        registrationMode: RegistrationMode.open,
        setupRequired: false,
        pairing: true,
        maxRecordBytes: LisoLimits.maxRecordCiphertextBytes,
        filePartBytes: LisoLimits.filePartBytes,
        maxMutationsPerBatch: LisoLimits.maxMutationsPerBatch,
        agentApprovals: relay.agentApprovals ? true : null,
        agentTrust: relay.agentApprovals ? true : null,
      ),
      time: DateTime.now().millisecondsSinceEpoch,
    );
  }

  @override
  Future<List<DeviceInfo>> devices() async {
    relay.calls.add('GET /v1/devices');
    return [for (final d in relay.devices) d.info];
  }

  @override
  Future<ApprovalInfo> createApproval(ApprovalCreateRequest req) async {
    relay.calls.add('POST /v1/approvals');
    final fault = relay.createFault?.call();
    if (fault != null) throw fault;
    if (!relay.agentApprovals) throw _err(404, ErrorCode.notFound);
    if (relay._rows.containsKey(req.approvalId)) {
      throw _err(409, ErrorCode.conflict);
    }
    final row = relay._rows[req.approvalId] = _Row(
      req,
      deviceId,
      DateTime.now().millisecondsSinceEpoch,
    );
    scheduleMicrotask(() => relay._created.add(req.approvalId));
    return row.info();
  }

  @override
  Future<ApprovalInfo> approval(String approvalId) async {
    relay.calls.add('GET /v1/approvals/$approvalId');
    final r = relay._rows[approvalId] ?? (throw _err(404, ErrorCode.notFound));
    return r.info();
  }

  @override
  Future<List<ApprovalInfo>> pendingApprovals() async {
    relay.calls.add('GET /v1/approvals?state=pending');
    final me = relay.devices.where((d) => d.deviceId == deviceId).firstOrNull;
    if (me?.info.platform == DevicePlatform.cli) {
      throw _err(403, ErrorCode.forbidden);
    }
    if (me?.info.revokedAt != null) throw _err(403, ErrorCode.deviceRevoked);
    final now = DateTime.now().millisecondsSinceEpoch;
    return [
      for (final r in relay._rows.values)
        if (r.state == ApprovalState.pending && r.req.expiresAt > now) r.info(),
    ];
  }

  @override
  Future<ApprovalInfo> answerApproval(
    String approvalId,
    ApprovalAnswerRequest req,
  ) async {
    relay.calls.add('POST /v1/approvals/$approvalId/answer');
    final fault = relay.answerFault?.call(approvalId);
    if (fault != null) throw fault;
    final r = relay._rows[approvalId] ?? (throw _err(404, ErrorCode.notFound));
    if (r.state != ApprovalState.pending) throw _err(409, ErrorCode.conflict);
    r
      ..answer = req
      ..state = ApprovalState.answered
      ..changed.add(null);
    return r.info();
  }

  @override
  Future<ApprovalWaitResponse> waitApproval(
    String approvalId, {
    int timeoutSeconds = LisoLimits.approvalWaitSeconds,
  }) async {
    relay.calls.add('GET /v1/approvals/$approvalId/wait');
    final r = relay._rows[approvalId] ?? (throw _err(404, ErrorCode.notFound));
    if (r.state == ApprovalState.pending) {
      final limit = Duration(seconds: timeoutSeconds) < relay.maxWait
          ? Duration(seconds: timeoutSeconds)
          : relay.maxWait;
      try {
        await r.changed.stream.first.timeout(limit);
      } on TimeoutException {
        // still pending
      }
    }
    final a = r.answer;
    return ApprovalWaitResponse(
      state: r.state,
      answer: a == null ? null : (relay.tamperAnswer?.call(a) ?? a),
    );
  }

  @override
  Future<void> cancelApproval(String approvalId) async {
    relay.calls.add('DELETE /v1/approvals/$approvalId');
    final r = relay._rows[approvalId] ?? (throw _err(404, ErrorCode.notFound));
    if (r.state != ApprovalState.pending) throw _err(409, ErrorCode.conflict);
    r
      ..state = ApprovalState.cancelled
      ..changed.add(null);
  }

  @override
  Future<void> putDevicePush(
    String deviceId,
    PushRegistrationRequest req,
  ) async {
    relay.calls.add('PUT /v1/devices/$deviceId/push');
    relay.push[deviceId] = req;
  }

  @override
  Future<void> deleteDevicePush(String deviceId) async {
    relay.calls.add('DELETE /v1/devices/$deviceId/push');
    relay.push.remove(deviceId);
  }
}

/// [AgentApprovalHost] for a [TestApprovalDevice] talking to a [FakeApprovalRelay].
class TestApprovalHost implements AgentApprovalHost {
  TestApprovalHost(this.device, this.relay, {Clock? clock})
    : clock = clock ?? const SystemClock(),
      api = relay.apiFor(device.deviceId);

  final TestApprovalDevice device;
  final FakeApprovalRelay relay;
  @override
  final Clock clock;
  @override
  final ApiClient api;

  /// How many times [refresh] ran.
  int refreshes = 0;

  @override
  String get accountId => device.account.accountId;
  @override
  String get deviceId => device.deviceId;

  @override
  Uint8List approvalKey() => cr.deriveAgentApprovalKey(device.account.amk);

  @override
  Uint8List get identityPublicKey => device.account.identity.publicKey;
  @override
  Uint8List get pqIdentityPublicKey => device.account.pqIdentity.publicKey;

  @override
  cr.HybridSignature sign(cr.AgentApprovalAnswerStatement statement) =>
      cr.signAgentApprovalAnswer(
        statement,
        device.keys.secretKey,
        device.pqKeys.secretKey,
        pqPublicKey: device.pqKeys.publicKey,
      );

  @override
  Map<String, Object?>? settingsPrefs() => device.account.prefs;

  @override
  Future<void> updateSettingsPrefs(
    void Function(Map<String, Object?> prefs) mutate,
  ) async => mutate(device.account.prefs);

  @override
  Future<void> refresh() async => refreshes++;
}
