// SPDX-License-Identifier: Apache-2.0
// Agent approvals on every device (SPEC §15.11; plan 2026-12-04-agent-approvals-everywhere).
//
// The requester (`liso mcp`) seals a request under HKDF(AMK, "liso/v2/agent-approval"), posts it
// and long-polls for an answer. An approver device opens it, shows it and hybrid-signs its answer
// with its device keys. The requester accepts an answer only after the SPEC §15.11 checks; any
// failure means deny.
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';
import '../transport/api_client.dart';
import 'devices.dart';

/// Settings-record pref holding which devices may approve agent requests (plan §6.3):
/// `[{"device_id": <uuid>, "added_at": <ms>}]`. Encrypted like every record, so the server can
/// neither read nor change it.
const String approverDevicesPrefKey = 'agents.approver_devices';

/// One entry of [approverDevicesPrefKey].
class ApproverDevice {
  const ApproverDevice({required this.deviceId, required this.addedAt});

  final String deviceId;
  final int addedAt;

  Map<String, Object?> toJson() => {'device_id': deviceId, 'added_at': addedAt};

  @override
  String toString() => 'ApproverDevice($deviceId)';
}

/// Reads [approverDevicesPrefKey] from a prefs map, skipping malformed and duplicate entries.
List<ApproverDevice> parseApproverDevices(Object? value) {
  if (value is! List) return const [];
  final seen = <String>{};
  final out = <ApproverDevice>[];
  for (final e in value) {
    if (e is! Map) continue;
    final id = e['device_id'];
    final at = e['added_at'];
    if (id is! String || !isUuid(id) || !seen.add(id.toLowerCase())) continue;
    out.add(
      ApproverDevice(
        deviceId: id.toLowerCase(),
        addedAt: at is num ? at.toInt() : 0,
      ),
    );
  }
  return out;
}

// ---------------------------------------------------------------- requester side types

/// A request this device sealed and posted. Keep it to verify and cancel.
class AgentApprovalHandle {
  AgentApprovalHandle({
    required this.approvalId,
    required this.accountId,
    required this.requesterDeviceId,
    required this.request,
    required this.requestHash,
  });

  final String approvalId;
  final String accountId;
  final String requesterDeviceId;

  /// What was sealed (the approver sees exactly this).
  final ApprovalRequestPlaintext request;

  /// SHA-256 of the exact sealed plaintext bytes.
  final Uint8List requestHash;

  int get expiresAt => request.expiresAt;

  bool _cancelled = false;

  /// Whether [AgentApprovalService.cancel] was called for this request.
  bool get isCancelled => _cancelled;
}

/// Why an answer was refused (SPEC §15.11 "CLI verification"). Every one means deny.
enum AgentApprovalRejection {
  /// The statement breaks a rule (version, ids, limits) or the answer is not well formed.
  malformed,

  /// `account_id` is another account.
  accountMismatch,

  /// `approval_id` is another request.
  approvalIdMismatch,

  /// `requester_device_id` is not this device.
  requesterMismatch,

  /// `request_hash` is not the hash of the request this device sealed.
  requestHashMismatch,

  /// `decided_at` is after `expires_at` plus 30 s of skew.
  expired,

  /// The approver device is not in the account's device list.
  unknownDevice,

  /// The approver device's statement or identity signatures do not check out.
  badDeviceStatement,

  /// The approver device was revoked.
  deviceRevoked,

  /// The approver device is a CLI.
  cliDevice,

  /// The approver device is not in `agents.approver_devices`.
  notApprover,

  /// The answer signatures do not verify with the approver device's keys.
  badSignature,
}

sealed class AgentApprovalVerification {
  const AgentApprovalVerification();
}

/// An answer that passed every check.
final class VerifiedAgentApproval extends AgentApprovalVerification {
  const VerifiedAgentApproval({
    required this.statement,
    required this.device,
    this.deviceName,
  });

  final cr.AgentApprovalAnswerStatement statement;

  /// The approver device, from the signed device list.
  final DeviceInfo device;

  /// What the account calls the approver device (its label, model or enrollment name).
  final String? deviceName;

  bool get approved => statement.decision == 'approve';
  String get approverDeviceId => statement.approverDeviceId;
  Duration get grant => Duration(seconds: statement.grantSeconds);
  Duration get pause => Duration(seconds: statement.pauseSeconds);

  /// "Trust this agent" (zero when not chosen).
  Duration get trust => Duration(seconds: statement.trustSeconds);

  /// [deviceName], else the enrollment name, else the platform. The fallbacks come from the
  /// identity-signed device statement, never the server's top-level fields.
  String get approverLabel {
    final n = device.statement.nameValue?.trim();
    // Phones enrolled by older apps signed "localhost" (all a sandboxed app sees): no name.
    final usable = n != null && n.isNotEmpty && n.toLowerCase() != 'localhost';
    return deviceName ?? (usable ? n : device.statement.platform.wire);
  }
}

/// An answer that failed a check (deny).
final class RejectedAgentApproval extends AgentApprovalVerification {
  const RejectedAgentApproval(this.reason, [this.message]);

  final AgentApprovalRejection reason;
  final String? message;

  @override
  String toString() =>
      'RejectedAgentApproval(${reason.name}${message == null ? '' : ': $message'})';
}

/// What [AgentApprovalService.waitForAnswer] ends with.
sealed class AgentApprovalWaitResult {
  const AgentApprovalWaitResult();
}

/// A verified answer (approve or deny).
final class AgentApprovalAnswered extends AgentApprovalWaitResult {
  const AgentApprovalAnswered(this.verified);
  final VerifiedAgentApproval verified;
}

/// An answer arrived but failed verification (deny).
final class AgentApprovalAnswerRejected extends AgentApprovalWaitResult {
  const AgentApprovalAnswerRejected(this.rejection);
  final RejectedAgentApproval rejection;
}

/// No answer: the request expired, was cancelled, or the deadline passed ([state] null).
final class AgentApprovalNotAnswered extends AgentApprovalWaitResult {
  const AgentApprovalNotAnswered(this.state);
  final ApprovalState? state;
}

// ---------------------------------------------------------------- approver side types

/// A request fetched by an approver device.
class AgentApprovalIncoming {
  AgentApprovalIncoming({
    required this.approvalId,
    required this.state,
    required this.requesterDeviceId,
    required this.expiresAt,
    required this.createdAt,
    this.request,
    this.requestHash,
  });

  final String approvalId;
  final ApprovalState state;
  final String requesterDeviceId;
  final int expiresAt;
  final int createdAt;

  /// The decrypted request while it is pending (null once it was answered or closed).
  final ApprovalRequestPlaintext? request;

  /// SHA-256 of the exact decrypted plaintext; the answer signs it.
  final Uint8List? requestHash;

  bool get isPending => state == ApprovalState.pending && request != null;
}

// ---------------------------------------------------------------- verification (pure)

/// The SPEC §15.11 "CLI verification", in order. [devices] is the account's device list
/// (`GET /v1/devices`) and [approverDeviceIds] the `agents.approver_devices` set. Never throws.
AgentApprovalVerification verifyAgentApproval({
  required AgentApprovalHandle request,
  required String accountId,
  required ApprovalAnswerRequest answer,
  required List<DeviceInfo> devices,
  required Iterable<String> approverDeviceIds,
  required Uint8List identityPublicKey,
  required Uint8List pqIdentityPublicKey,
  String? Function(DeviceInfo device)? nameOf,
}) {
  final cr.AgentApprovalAnswerStatement s;
  final cr.HybridSignature sig;
  try {
    s = cr.AgentApprovalAnswerStatement.fromJson(answer.statement.toJson());
    sig = cr.HybridSignature(
      ed25519: unb64(answer.signature),
      mldsa65: unb64(answer.pqSignature),
    );
  } on Object {
    return const RejectedAgentApproval(
      AgentApprovalRejection.malformed,
      'unreadable answer',
    );
  }
  final ruleError = cr.agentApprovalStatementError(s);
  if (ruleError != null) {
    return RejectedAgentApproval(AgentApprovalRejection.malformed, ruleError);
  }
  // 1. ids and the request hash
  if (s.accountId != accountId.toLowerCase()) {
    return const RejectedAgentApproval(AgentApprovalRejection.accountMismatch);
  }
  if (s.approvalId != request.approvalId.toLowerCase()) {
    return const RejectedAgentApproval(
      AgentApprovalRejection.approvalIdMismatch,
    );
  }
  if (s.requesterDeviceId != request.requesterDeviceId.toLowerCase()) {
    return const RejectedAgentApproval(
      AgentApprovalRejection.requesterMismatch,
    );
  }
  if (!cr.agentApprovalRequestHashMatches(s, request.requestHash)) {
    return const RejectedAgentApproval(
      AgentApprovalRejection.requestHashMismatch,
    );
  }
  // 2. decided before expiry (with skew)
  if (s.decidedAt > request.expiresAt + cr.agentApprovalSkewMs) {
    return const RejectedAgentApproval(AgentApprovalRejection.expired);
  }
  // 3. the approver device
  final d = devices.where((x) => x.deviceId == s.approverDeviceId).firstOrNull;
  if (d == null) {
    return const RejectedAgentApproval(AgentApprovalRejection.unknownDevice);
  }
  final check = verifyDeviceEnrollment(
    d,
    accountId: s.accountId,
    identityPublicKey: identityPublicKey,
    pqIdentityPublicKey: pqIdentityPublicKey,
  );
  if (!check.ok) {
    return const RejectedAgentApproval(
      AgentApprovalRejection.badDeviceStatement,
    );
  }
  if (d.revokedAt != null) {
    return const RejectedAgentApproval(AgentApprovalRejection.deviceRevoked);
  }
  if (d.platform == DevicePlatform.cli ||
      d.statement.platform == DevicePlatform.cli) {
    return const RejectedAgentApproval(AgentApprovalRejection.cliDevice);
  }
  final set = {for (final id in approverDeviceIds) id.toLowerCase()};
  if (!set.contains(s.approverDeviceId)) {
    return const RejectedAgentApproval(AgentApprovalRejection.notApprover);
  }
  // 4. both answer signatures
  final Uint8List edPk;
  final Uint8List pqPk;
  try {
    edPk = unb64(d.devicePubkey);
    pqPk = unb64(d.pqDevicePubkey);
  } on Object {
    return const RejectedAgentApproval(
      AgentApprovalRejection.badDeviceStatement,
    );
  }
  bool ok;
  try {
    ok = cr.verifyAgentApprovalAnswer(s, sig, edPk, pqPk);
  } on Object {
    ok = false;
  }
  if (!ok) {
    return const RejectedAgentApproval(AgentApprovalRejection.badSignature);
  }
  return VerifiedAgentApproval(
    statement: s,
    device: d,
    deviceName: nameOf?.call(d),
  );
}

// ---------------------------------------------------------------- host

/// What the approvals service needs from the account. [AgentApprovalService.new] adapts a
/// [Liso]; tests supply their own.
abstract interface class AgentApprovalHost {
  String get accountId;
  String get deviceId;
  ApiClient get api;
  Clock get clock;

  /// HKDF(AMK, "liso/v2/agent-approval"); the caller wipes it. Throws while locked.
  Uint8List approvalKey();

  /// The account's identity public keys (Ed25519, ML-DSA-65).
  Uint8List get identityPublicKey;
  Uint8List get pqIdentityPublicKey;

  /// Hybrid-signs with this device's keys (purpose `agent_approval`).
  cr.HybridSignature sign(cr.AgentApprovalAnswerStatement statement);

  /// The personal settings record's prefs, or null while locked.
  Map<String, Object?>? settingsPrefs();

  /// Changes the settings record's prefs. Throws while locked.
  Future<void> updateSettingsPrefs(
    void Function(Map<String, Object?> prefs) mutate,
  );

  /// Pulls the latest records (so the approver set is current). Best effort.
  Future<void> refresh();
}

class _LisoApprovalHost implements AgentApprovalHost {
  _LisoApprovalHost(this.liso);
  final Liso liso;

  @override
  String get accountId => liso.accountId;
  @override
  String get deviceId => liso.deviceId;
  @override
  ApiClient get api => liso.requireApi;
  @override
  Clock get clock => liso.clock;

  @override
  Uint8List approvalKey() => cr.deriveAgentApprovalKey(liso.keys.amk);

  @override
  Uint8List get identityPublicKey => unb64(
    (liso.account ?? (throw const LisoStateException('no account')))
        .info
        .identityPubkey,
  );
  @override
  Uint8List get pqIdentityPublicKey => unb64(
    (liso.account ?? (throw const LisoStateException('no account')))
        .info
        .pqIdentityPubkey,
  );

  @override
  cr.HybridSignature sign(cr.AgentApprovalAnswerStatement statement) =>
      (liso.session ?? (throw const LisoStateException('not online')))
          .signAgentApprovalAnswer(statement);

  @override
  Map<String, Object?>? settingsPrefs() => liso.devices.settingsPrefs();

  @override
  Future<void> updateSettingsPrefs(
    void Function(Map<String, Object?> prefs) mutate,
  ) async {
    if (!liso.isUnlocked) throw const LisoLockedException();
    await liso.devices.updateSettingsPrefs(mutate);
  }

  @override
  Future<void> refresh() => liso.syncNow();
}

// ---------------------------------------------------------------- service

/// `liso.approvals`: agent approvals relayed through the sync server (SPEC §15.11).
class AgentApprovalService {
  AgentApprovalService(Liso liso) : _host = _LisoApprovalHost(liso);

  /// For tests and embedders with their own account plumbing.
  AgentApprovalService.withHost(AgentApprovalHost host) : _host = host;

  final AgentApprovalHost _host;

  /// Pause between polls when the server answers `pending` early, and after a network error.
  Duration retryDelay = const Duration(seconds: 1);

  /// How long [approverDevicesFresh] trusts the last sync (plan §6.3: 60 s).
  Duration approverSetMaxAge = const Duration(seconds: 60);

  int? _lastRefreshMs;
  final Map<String, AgentApprovalIncoming> _fetched = {};
  final _events = StreamController<WsServerMessage>.broadcast();

  /// Live `approval_requested` and `approval_closed` events from the account socket.
  Stream<WsServerMessage> get events => _events.stream;

  /// Called by [Liso] for each account-socket event.
  void handleSocketEvent(WsServerMessage e) {
    if (e is ApprovalClosedEvent) _fetched.remove(e.approvalId);
    if (e is ApprovalRequestedEvent || e is ApprovalClosedEvent) {
      if (!_events.isClosed) _events.add(e);
    }
  }

  /// Drops the decrypted requests fetched so far. [Liso] calls it on lock, sign-out and close,
  /// so request contents do not outlive the vault keys; answering needs a fresh fetch.
  void forgetFetched() => _fetched.clear();

  Future<void> dispose() async {
    _fetched.clear();
    await _events.close();
  }

  /// Whether the server relays approvals (`capabilities.agent_approvals`). Old servers lack it.
  Future<bool> serverSupportsAgentApprovals() async =>
      (await _host.api.meta()).capabilities.agentApprovals == true;

  /// Whether the server relays `trust_seconds` answers (`capabilities.agent_trust`). An older
  /// server would drop the field and break the answer's signature, so trust is offered only here.
  Future<bool> serverSupportsAgentTrust() async =>
      (await _host.api.meta()).capabilities.agentTrust == true;

  // ------------------------------------------------------------------ approver set

  /// The approver set from the local copy of the settings record (empty while locked).
  List<ApproverDevice> approverDevices() =>
      parseApproverDevices(_host.settingsPrefs()?[approverDevicesPrefKey]);

  /// Whether this device is in the approver set.
  bool get isThisDeviceApprover {
    final me = _host.deviceId.toLowerCase();
    return approverDevices().any((d) => d.deviceId == me);
  }

  /// The approver set after a sync, unless the last sync is newer than [approverSetMaxAge].
  /// A failed sync falls back to the local copy.
  Future<List<ApproverDevice>> approverDevicesFresh({
    bool force = false,
  }) async {
    final now = _host.clock.nowMs();
    final last = _lastRefreshMs;
    if (force ||
        last == null ||
        now - last >= approverSetMaxAge.inMilliseconds) {
      try {
        await _host.refresh();
        _lastRefreshMs = now;
      } on Object {
        // offline: use what is cached
      }
    }
    return approverDevices();
  }

  /// Adds this device to (or removes it from) the approver set ("Approve agent requests on
  /// this device"). Push registration is separate: [registerPush] / [unregisterPush].
  Future<void> setThisDeviceApprover(bool enabled) async {
    final me = _host.deviceId.toLowerCase();
    final now = _host.clock.nowMs();
    await _host.updateSettingsPrefs((p) {
      final list = parseApproverDevices(p[approverDevicesPrefKey]);
      final has = list.any((d) => d.deviceId == me);
      if (enabled == has) return;
      final next = enabled
          ? [...list, ApproverDevice(deviceId: me, addedAt: now)]
          : [
              for (final d in list)
                if (d.deviceId != me) d,
            ];
      _store(p, next);
    });
  }

  /// Removes device [deviceId] from the approver set (Settings › Agent approvals).
  Future<void> removeApprover(String deviceId) async {
    final id = deviceId.toLowerCase();
    await _host.updateSettingsPrefs((p) {
      final list = parseApproverDevices(p[approverDevicesPrefKey]);
      if (!list.any((d) => d.deviceId == id)) return;
      _store(p, [
        for (final d in list)
          if (d.deviceId != id) d,
      ]);
    });
  }

  static void _store(Map<String, Object?> p, List<ApproverDevice> list) {
    if (list.isEmpty) {
      p.remove(approverDevicesPrefKey);
    } else {
      p[approverDevicesPrefKey] = [for (final d in list) d.toJson()];
    }
  }

  // ------------------------------------------------------------------ push

  /// `PUT /v1/devices/<this device>/push`. Use [PushProvider.socket] when the device has no
  /// push provider, so the server still routes live `approval_requested` events to it.
  Future<void> registerPush({
    required PushProvider provider,
    String? token,
    String? endpoint,
    WebPushKeys? keys,
    PushEnvironment? env,
    String? liveActivityToken,
  }) => _host.api.putDevicePush(
    _host.deviceId,
    PushRegistrationRequest(
      provider: provider,
      token: token,
      endpoint: endpoint,
      keys: keys,
      env: env,
      liveActivityToken: liveActivityToken,
    ),
  );

  /// `DELETE /v1/devices/<this device>/push`.
  Future<void> unregisterPush() => _host.api.deleteDevicePush(_host.deviceId);

  // ------------------------------------------------------------------ requester

  /// Seals and posts a request (SPEC §15.11). The SDK fills in the approval id, the times
  /// (`expires_at` = `requested_at` + 120 s), the nonce and this device as the requester.
  /// Long untrusted texts are shortened to fit the 8 KiB limit.
  Future<AgentApprovalHandle> createRequest({
    required AgentApprovalAction action,
    required String tool,
    required String profile,
    required AgentApprovalClient client,
    AgentApprovalItem? item,
    String? field,
    String? reason,
    String? detail,
    required String hostname,
    bool? grantable,
    int maxGrantSeconds = 0,
    int maxTrustSeconds = 0,
  }) async {
    final now = _host.clock.nowMs();
    final approvalId = newUuidV7(clock: _host.clock);
    final requester = _host.deviceId.toLowerCase();
    final expiresAt = now + LisoLimits.approvalSeconds * 1000;
    final canGrant =
        grantable ??
        (action == AgentApprovalAction.read ||
            action == AgentApprovalAction.write);
    final maxGrant = canGrant
        ? maxGrantSeconds.clamp(0, LisoLimits.maxApprovalGrantSeconds)
        : 0;
    // "Trust this agent" covers reads, changes and creates (SPEC §15.12).
    final canTrust =
        action == AgentApprovalAction.read ||
        action == AgentApprovalAction.write ||
        action == AgentApprovalAction.create;
    final maxTrust = canTrust && maxTrustSeconds > 0
        ? maxTrustSeconds.clamp(1, LisoLimits.maxAgentTrustSeconds)
        : null;
    final nonceB64 = b64(cr.randomBytes(16));
    var reasonMax = 500;
    var detailMax = 1000;
    ApprovalRequestPlaintext build() => ApprovalRequestPlaintext(
      action: action,
      tool: _cut(tool, 64)!,
      profile: _cut(profile, 64)!,
      client: AgentApprovalClient(
        nameValue: _cut(client.nameValue, 80)!,
        version: _cut(client.version, 40)!,
      ),
      item: item == null
          ? null
          : AgentApprovalItem(
              id: _cut(item.id, 64)!,
              title: _cut(item.title, 200)!,
              vaultId: _cut(item.vaultId, 64)!,
              vault: _cut(item.vault, 120)!,
              folder: _cut(item.folder, 120),
            ),
      field: _cut(field, 120),
      reason: _cut(reason, reasonMax),
      detail: _cut(detail, detailMax),
      requestedAt: now,
      expiresAt: expiresAt,
      nonceB64: nonceB64,
      requester: AgentApprovalRequester(
        deviceId: requester,
        hostname: _cut(hostname, 120)!,
      ),
      grantable: canGrant,
      maxGrantSeconds: maxGrant,
      maxTrustSeconds: maxTrust,
    );
    var req = build();
    var plaintext = cr.encodeAgentApprovalRequest(req.toJson());
    while (plaintext.length + 16 > LisoLimits.maxApprovalCiphertextBytes) {
      if (reasonMax == 0 && detailMax == 0) {
        throw const LisoSdkException('approval request too large');
      }
      reasonMax = reasonMax ~/ 2;
      detailMax = detailMax ~/ 2;
      if (reasonMax < 16) reasonMax = 0;
      if (detailMax < 16) detailMax = 0;
      req = build();
      plaintext = cr.encodeAgentApprovalRequest(req.toJson());
    }
    final key = _host.approvalKey();
    final cr.SealedAgentApprovalRequest sealed;
    try {
      sealed = cr.sealAgentApprovalRequest(
        approvalKey: key,
        context: cr.AgentApprovalContext(
          accountId: uuidBytes(_host.accountId),
          approvalId: uuidBytes(approvalId),
          requesterDeviceId: uuidBytes(requester),
          expiresAtMs: expiresAt,
        ),
        plaintext: plaintext,
      );
    } finally {
      cr.wipe(key);
    }
    await _host.api.createApproval(
      ApprovalCreateRequest(
        approvalId: approvalId,
        nonce: b64(sealed.nonce),
        ciphertext: b64(sealed.ciphertext),
        expiresAt: expiresAt,
        clientHint: clientHint(client.nameValue),
      ),
    );
    return AgentApprovalHandle(
      approvalId: approvalId,
      accountId: _host.accountId.toLowerCase(),
      requesterDeviceId: requester,
      request: req,
      requestHash: sealed.requestHash,
    );
  }

  /// The AI app's name in plaintext for the iPhone Live Activity (SPEC §15.11): controls and
  /// invisible format characters removed, whitespace collapsed, at most 40 characters and 64
  /// UTF-16 units. Null when nothing is left. The server normalizes it again.
  static String? clientHint(String name) {
    final cleaned = name
        .replaceAll(
          RegExp(
            '[\u0000-\u001F\u007F-\u009F\u00AD\u061C\u180E'
            '\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]',
          ),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty) return null;
    var runes = cleaned.runes.take(40).toList();
    while (String.fromCharCodes(runes).length > 64) {
      runes = runes.sublist(0, runes.length - 1);
    }
    final out = String.fromCharCodes(runes).trim();
    return out.isEmpty ? null : out;
  }

  static String? _cut(String? s, int max) {
    if (s == null) return null;
    if (max <= 0) return null;
    final runes = s.runes;
    if (runes.length <= max) return s;
    return '${String.fromCharCodes(runes.take(max - 1))}…';
  }

  /// Withdraws a request (a local approver won, or the agent call ended). Best effort.
  Future<void> cancel(AgentApprovalHandle handle) async {
    handle._cancelled = true;
    try {
      await _host.api.cancelApproval(handle.approvalId);
    } on LisoSdkException {
      // already closed, or offline: it expires on its own
    }
  }

  /// Checks [answer] against [handle] (SPEC §15.11), fetching the device list and the approver
  /// set unless given.
  Future<AgentApprovalVerification> verifyAnswer(
    AgentApprovalHandle handle,
    ApprovalAnswerRequest answer, {
    List<DeviceInfo>? devices,
    List<ApproverDevice>? approvers,
  }) async {
    final list = devices ?? await _host.api.devices();
    final set = approvers ?? await approverDevicesFresh();
    return verifyAgentApproval(
      request: handle,
      accountId: _host.accountId,
      answer: answer,
      devices: list,
      approverDeviceIds: [for (final a in set) a.deviceId],
      identityPublicKey: _host.identityPublicKey,
      pqIdentityPublicKey: _host.pqIdentityPublicKey,
      nameOf: _nameOf,
    );
  }

  String? _nameOf(DeviceInfo d) {
    final prefs = _host.settingsPrefs();
    final label = prefs?['${DeviceService.labelPrefPrefix}${d.deviceId}'];
    if (label is String && label.trim().isNotEmpty) return label.trim();
    final details = prefs?['${DeviceService.detailsPrefPrefix}${d.deviceId}'];
    if (details is Map) {
      final m = DeviceDetails.fromJson(Map<String, Object?>.from(details))
          .modelLabel;
      if (m != null && m.isNotEmpty) return m;
    }
    // The enrollment name the device's identity signature covers (the top-level copy is
    // server-controlled).
    final n = d.statement.nameValue?.trim();
    return n == null || n.isEmpty ? null : n;
  }

  /// Long-polls until a verified answer, a rejected answer, the request closing, or
  /// [deadline] (default: the request's `expires_at`). Network errors are retried until then.
  Future<AgentApprovalWaitResult> waitForAnswer(
    AgentApprovalHandle handle, {
    DateTime? deadline,
  }) async {
    final end = deadline?.millisecondsSinceEpoch ?? handle.expiresAt;
    while (true) {
      if (handle.isCancelled) {
        return const AgentApprovalNotAnswered(ApprovalState.cancelled);
      }
      final started = _host.clock.nowMs();
      final remaining = end - started;
      if (remaining <= 0) return const AgentApprovalNotAnswered(null);
      ApprovalWaitResponse r;
      try {
        r = await _host.api.waitApproval(
          handle.approvalId,
          timeoutSeconds: math.min(
            LisoLimits.approvalWaitSeconds,
            math.max(1, (remaining / 1000).ceil()),
          ),
        );
      } on LisoApiException catch (e) {
        if (e.status == 404 || e.code == ErrorCode.notFound) {
          return const AgentApprovalNotAnswered(ApprovalState.expired);
        }
        await _pause(end);
        continue;
      } on LisoSdkException {
        await _pause(end);
        continue;
      } on Object {
        return const AgentApprovalAnswerRejected(
          RejectedAgentApproval(
            AgentApprovalRejection.malformed,
            'unreadable server answer',
          ),
        );
      }
      if (handle.isCancelled) {
        return const AgentApprovalNotAnswered(ApprovalState.cancelled);
      }
      switch (r.state) {
        case ApprovalState.answered:
          final a = r.answer;
          if (a == null) {
            return const AgentApprovalAnswerRejected(
              RejectedAgentApproval(
                AgentApprovalRejection.malformed,
                'answered without an answer',
              ),
            );
          }
          final v = await verifyAnswer(handle, a);
          return switch (v) {
            VerifiedAgentApproval() => AgentApprovalAnswered(v),
            RejectedAgentApproval() => AgentApprovalAnswerRejected(v),
          };
        case ApprovalState.cancelled:
        case ApprovalState.expired:
          return AgentApprovalNotAnswered(r.state);
        case ApprovalState.pending:
          if (_host.clock.nowMs() - started < retryDelay.inMilliseconds) {
            await _pause(end);
          }
      }
    }
  }

  Future<void> _pause(int endMs) async {
    final left = endMs - _host.clock.nowMs();
    if (left <= 0) return;
    await Future<void>.delayed(
      Duration(milliseconds: math.min(left, retryDelay.inMilliseconds)),
    );
  }

  // ------------------------------------------------------------------ approver

  /// Fetches and decrypts request [approvalId] (after an `approval_requested` event or a push).
  /// Once it is answered or closed, [AgentApprovalIncoming.request] is null. Throws
  /// [LisoSecurityException] when the ciphertext does not open or is malformed.
  Future<AgentApprovalIncoming> fetchRequest(String approvalId) async {
    final info = await _host.api.approval(approvalId);
    if (info.approvalId.toLowerCase() != approvalId.toLowerCase()) {
      throw const LisoSecurityException('the server sent another approval');
    }
    return _open(info);
  }

  /// The account's pending, unexpired requests, decrypted, oldest first: requests made while
  /// this app was closed, locked or offline, which no socket event or push announced. A request
  /// that does not open is skipped (the server cannot forge one; it is junk or tampered).
  /// Throws [LisoLockedException] while locked when there is a request to open (decrypting
  /// needs the AMK); use [pendingIds] then.
  Future<List<AgentApprovalIncoming>> pending() async {
    final infos = await _host.api.pendingApprovals();
    final now = _host.clock.nowMs();
    final out = <AgentApprovalIncoming>[];
    for (final info in infos) {
      final open = info.state == ApprovalState.pending && info.expiresAt > now;
      final mine =
          info.requesterDeviceId.toLowerCase() == _host.deviceId.toLowerCase();
      if (!open || mine) continue;
      try {
        final inc = await _open(info);
        if (inc.isPending) out.add(inc);
      } on LisoSecurityException {
        continue;
      }
    }
    return out;
  }

  /// The ids of the pending, unexpired requests, without decrypting them. Works while locked
  /// when the session is open (Liso.keepAccountSocketWhenLocked), so a locked app can say
  /// "An agent is waiting" for requests it missed.
  Future<List<String>> pendingIds() async {
    final now = _host.clock.nowMs();
    final me = _host.deviceId.toLowerCase();
    return [
      for (final info in await _host.api.pendingApprovals())
        if (info.state == ApprovalState.pending &&
            info.expiresAt > now &&
            info.requesterDeviceId.toLowerCase() != me)
          info.approvalId.toLowerCase(),
    ];
  }

  Future<AgentApprovalIncoming> _open(ApprovalInfo info) async {
    final approvalId = info.approvalId.toLowerCase();
    final ct = info.ciphertext;
    final nonce = info.nonce;
    if (info.state != ApprovalState.pending || ct == null || nonce == null) {
      _fetched.remove(approvalId);
      return AgentApprovalIncoming(
        approvalId: info.approvalId,
        state: info.state,
        requesterDeviceId: info.requesterDeviceId,
        expiresAt: info.expiresAt,
        createdAt: info.createdAt,
      );
    }
    final key = _host.approvalKey();
    final cr.OpenedAgentApprovalRequest opened;
    final ApprovalRequestPlaintext req;
    try {
      opened = cr.openAgentApprovalRequest(
        approvalKey: key,
        context: cr.AgentApprovalContext(
          accountId: uuidBytes(_host.accountId),
          approvalId: uuidBytes(info.approvalId),
          requesterDeviceId: uuidBytes(info.requesterDeviceId),
          expiresAtMs: info.expiresAt,
        ),
        nonce: unb64(nonce),
        ciphertext: unb64(ct),
      );
      req = ApprovalRequestPlaintext.fromJson(opened.request);
    } on cr.LisoCryptoException catch (e) {
      throw LisoSecurityException('approval request rejected: ${e.code.name}');
    } on Object {
      throw const LisoSecurityException('approval request is malformed');
    } finally {
      cr.wipe(key);
    }
    final incoming = AgentApprovalIncoming(
      approvalId: info.approvalId.toLowerCase(),
      state: info.state,
      requesterDeviceId: info.requesterDeviceId.toLowerCase(),
      expiresAt: info.expiresAt,
      createdAt: info.createdAt,
      request: req,
      requestHash: opened.requestHash,
    );
    _fetched[incoming.approvalId] = incoming;
    return incoming;
  }

  /// Signs and posts this device's answer to request [approvalId], which must have been
  /// fetched with [fetchRequest] (the answer binds the hash of exactly what was shown).
  /// `grantSeconds` is capped by the request (0 unless grantable) and dropped on deny;
  /// `pauseSeconds` is dropped on approve. `trustSeconds` ("Trust this agent") is capped by the
  /// request's `max_trust_seconds` (0 when not offered) and replaces the grant. Throws [LisoStateException] when this device is not
  /// an approver or the request expired, and [LisoApiException] (409) when another device
  /// answered first.
  Future<ApprovalInfo> answer(
    String approvalId, {
    required AgentApprovalDecision decision,
    int grantSeconds = 0,
    int pauseSeconds = 0,
    int trustSeconds = 0,
  }) async {
    final id = approvalId.toLowerCase();
    final inc = _fetched[id];
    final req = inc?.request;
    final hash = inc?.requestHash;
    if (inc == null || req == null || hash == null) {
      throw const LisoStateException('fetch the approval request first');
    }
    if (!isThisDeviceApprover) {
      throw const LisoStateException(
        'this device is not set to approve agent requests',
      );
    }
    final now = _host.clock.nowMs();
    if (now > inc.expiresAt) {
      _fetched.remove(id);
      throw const LisoStateException('the approval request expired');
    }
    final approve = decision == AgentApprovalDecision.approve;
    final maxTrust = req.maxTrustSeconds ?? 0;
    final trust = approve && maxTrust > 0 ? trustSeconds.clamp(0, maxTrust) : 0;
    final grant = approve && req.grantable && trust == 0
        ? grantSeconds.clamp(0, req.maxGrantSeconds)
        : 0;
    final pause = approve
        ? 0
        : pauseSeconds.clamp(0, LisoLimits.maxApprovalPauseSeconds);
    final s = cr.AgentApprovalAnswerStatement(
      accountId: _host.accountId.toLowerCase(),
      approvalId: id,
      requestHash: b64(hash),
      requesterDeviceId: inc.requesterDeviceId,
      approverDeviceId: _host.deviceId.toLowerCase(),
      decision: decision.wire,
      grantSeconds: grant,
      pauseSeconds: pause,
      decidedAt: now,
      trustSeconds: trust,
    );
    final sig = _host.sign(s);
    final info = await _host.api.answerApproval(
      id,
      ApprovalAnswerRequest(
        statement: ApprovalAnswerStatement.fromJson(s.toJson()),
        signature: b64(sig.ed25519),
        pqSignature: b64(sig.mldsa65),
      ),
    );
    _fetched.remove(id);
    return info;
  }
}
