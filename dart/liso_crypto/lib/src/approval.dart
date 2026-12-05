// Agent approvals (SPEC §15.11): the encrypted request relayed by the sync server and the
// hybrid-signed answer statement (purpose `agent_approval`).
import 'dart:convert';
import 'dart:typed_data';

import 'aead.dart';
import 'encoding.dart';
import 'errors.dart';
import 'hash.dart';
import 'pq_sign.dart';

const agentApprovalLabel = 'liso/v2/agent-approval';

/// Max request ciphertext (plaintext + 16-byte tag).
const agentApprovalMaxCiphertextBytes = 8192;
const agentApprovalMaxGrantSeconds = 28800;
const agentApprovalMaxPauseSeconds = 86400;

/// Longest "Trust this agent" grant (`trust_seconds`, SPEC §15.11).
const agentApprovalMaxTrustSeconds = 86400;

/// HKDF label of the key that authenticates stored agent trust (SPEC §15.12).
const agentTrustLabel = 'liso/v2/agent-trust';

/// Clock skew the CLI allows between `decided_at` and `expires_at`.
const agentApprovalSkewMs = 30000;
const agentApprovalSignaturePurpose = 'agent_approval';

const _maxSafeInt = 9007199254740991;

class AgentApprovalContext {
  AgentApprovalContext({
    required this.accountId,
    required this.approvalId,
    required this.requesterDeviceId,
    required this.expiresAtMs,
  });

  /// 16 raw bytes each.
  final Uint8List accountId;
  final Uint8List approvalId;
  final Uint8List requesterDeviceId;

  /// Unix time in milliseconds.
  final int expiresAtMs;
}

class SealedAgentApprovalRequest {
  SealedAgentApprovalRequest({
    required this.ciphertext,
    required this.nonce,
    required this.requestHash,
  });

  final Uint8List ciphertext;
  final Uint8List nonce;

  /// SHA-256 of the exact plaintext bytes.
  final Uint8List requestHash;
}

class OpenedAgentApprovalRequest {
  OpenedAgentApprovalRequest({
    required this.plaintext,
    required this.request,
    required this.requestHash,
  });

  final Uint8List plaintext;

  /// The parsed plaintext object (contracts `ApprovalRequestPlaintext`).
  final Map<String, Object?> request;
  final Uint8List requestHash;
}

/// Contracts `ApprovalAnswerStatement` (SPEC §15.11).
class AgentApprovalAnswerStatement {
  AgentApprovalAnswerStatement({
    this.v = 1,
    required this.accountId,
    required this.approvalId,
    required this.requestHash,
    required this.requesterDeviceId,
    required this.approverDeviceId,
    required this.decision,
    required this.grantSeconds,
    required this.pauseSeconds,
    required this.decidedAt,
    this.trustSeconds = 0,
  });

  /// Reads the wire JSON. Wrong types are `invalid_argument`.
  factory AgentApprovalAnswerStatement.fromJson(Map<String, Object?> json) {
    T get<T>(String k) {
      final v = json[k];
      if (v is! T) {
        fail(LisoErrorCode.invalidArgument, 'approval statement: $k');
      }
      return v;
    }

    return AgentApprovalAnswerStatement(
      v: get<int>('v'),
      accountId: get<String>('account_id'),
      approvalId: get<String>('approval_id'),
      requestHash: get<String>('request_hash'),
      requesterDeviceId: get<String>('requester_device_id'),
      approverDeviceId: get<String>('approver_device_id'),
      decision: get<String>('decision'),
      grantSeconds: get<int>('grant_seconds'),
      pauseSeconds: get<int>('pause_seconds'),
      decidedAt: get<int>('decided_at'),
      trustSeconds: json.containsKey('trust_seconds')
          ? get<int>('trust_seconds')
          : 0,
    );
  }

  final int v;
  final String accountId;
  final String approvalId;

  /// base64url of the 32-byte request hash.
  final String requestHash;
  final String requesterDeviceId;
  final String approverDeviceId;

  /// `approve` or `deny`.
  final String decision;
  final int grantSeconds;
  final int pauseSeconds;
  final int decidedAt;

  /// "Trust this agent" for this long (reads, edits and creates of the profile without asking).
  /// 0 (the default) is omitted from the JSON, so older statements sign the same bytes.
  final int trustSeconds;

  Map<String, Object?> toJson() => {
    'v': v,
    'account_id': accountId,
    'approval_id': approvalId,
    'request_hash': requestHash,
    'requester_device_id': requesterDeviceId,
    'approver_device_id': approverDeviceId,
    'decision': decision,
    'grant_seconds': grantSeconds,
    'pause_seconds': pauseSeconds,
    'decided_at': decidedAt,
    if (trustSeconds != 0) 'trust_seconds': trustSeconds,
  };
}

// ---------------------------------------------------------------- request

/// aad = T("liso/v2/agent-approval", account_id, approval_id, requester_device_id, u64 expires_at_ms).
Uint8List agentApprovalAad(AgentApprovalContext ctx) {
  requireLength(ctx.accountId, 16, 'accountId');
  requireLength(ctx.approvalId, 16, 'approvalId');
  requireLength(ctx.requesterDeviceId, 16, 'requesterDeviceId');
  return encodeTuple([
    agentApprovalLabel,
    ctx.accountId,
    ctx.approvalId,
    ctx.requesterDeviceId,
    u64(ctx.expiresAtMs),
  ]);
}

/// request_hash = SHA-256(plaintext bytes).
Uint8List agentApprovalRequestHash(Uint8List plaintext) => sha256(plaintext);

/// Canonical JSON bytes of a request plaintext object (`v` must be 1; omit absent fields).
Uint8List encodeAgentApprovalRequest(Map<String, Object?> request) {
  if (request['v'] != 1) {
    fail(LisoErrorCode.invalidArgument, 'request v must be 1');
  }
  return utf8Bytes(_canonical(request));
}

Map<String, Object?> _checkPlaintext(
  Uint8List plaintext,
  AgentApprovalContext ctx,
  LisoErrorCode code,
) {
  final String text;
  try {
    text = fromUtf8(plaintext);
  } on LisoCryptoException {
    fail(code, 'request is not UTF-8');
  }
  final Object? parsed;
  try {
    parsed = jsonDecode(text);
  } on FormatException {
    fail(code, 'request is not JSON');
  }
  if (parsed is! Map<String, Object?>) {
    fail(code, 'request is not a JSON object');
  }
  if (parsed['v'] != 1) {
    fail(
      code == LisoErrorCode.malformed ? LisoErrorCode.unsupported : code,
      'request version',
    );
  }
  final expiresAt = parsed['expires_at'];
  if (expiresAt is! num || expiresAt != ctx.expiresAtMs) {
    fail(code, 'expires_at does not match the AAD');
  }
  final requester = parsed['requester'];
  if (requester is! Map<String, Object?> ||
      requester['device_id'] != uuidFromBytes(ctx.requesterDeviceId)) {
    fail(code, 'requester.device_id does not match the AAD');
  }
  return parsed;
}

/// Seals a request plaintext (SPEC §15.11). Production code never passes [nonce].
SealedAgentApprovalRequest sealAgentApprovalRequest({
  required Uint8List approvalKey,
  required AgentApprovalContext context,
  required Uint8List plaintext,
  Uint8List? nonce,
}) {
  requireLength(approvalKey, 32, 'approvalKey');
  final aad = agentApprovalAad(context);
  if (plaintext.length + 16 > agentApprovalMaxCiphertextBytes) {
    fail(LisoErrorCode.tooLarge, 'approval request too large');
  }
  _checkPlaintext(plaintext, context, LisoErrorCode.invalidArgument);
  final n = nonce ?? newNonce();
  final ct = aeadEncrypt(approvalKey, n, plaintext, aad);
  return SealedAgentApprovalRequest(
    ciphertext: ct,
    nonce: n,
    requestHash: agentApprovalRequestHash(plaintext),
  );
}

/// Opens a request, checking in the SPEC §15.11 order.
OpenedAgentApprovalRequest openAgentApprovalRequest({
  required Uint8List approvalKey,
  required AgentApprovalContext context,
  required Uint8List nonce,
  required Uint8List ciphertext,
}) {
  requireLength(approvalKey, 32, 'approvalKey');
  final aad = agentApprovalAad(context);
  if (ciphertext.length > agentApprovalMaxCiphertextBytes) {
    fail(LisoErrorCode.tooLarge, 'approval request too large');
  }
  if (nonce.length != 24) {
    fail(LisoErrorCode.malformed, 'nonce must be 24 bytes');
  }
  final plaintext = aeadDecrypt(approvalKey, nonce, ciphertext, aad);
  final request = _checkPlaintext(plaintext, context, LisoErrorCode.malformed);
  return OpenedAgentApprovalRequest(
    plaintext: plaintext,
    request: request,
    requestHash: agentApprovalRequestHash(plaintext),
  );
}

// ---------------------------------------------------------------- answer

final _uuidLower = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

bool _intIn(int v, int max) => v >= 0 && v <= max;

/// The reason a statement breaks a SPEC §15.11 rule, or null when it is valid.
String? agentApprovalStatementError(AgentApprovalAnswerStatement s) {
  if (s.v != 1) return 'v';
  final ids = {
    'account_id': s.accountId,
    'approval_id': s.approvalId,
    'requester_device_id': s.requesterDeviceId,
    'approver_device_id': s.approverDeviceId,
  };
  for (final e in ids.entries) {
    if (!_uuidLower.hasMatch(e.value)) return e.key;
  }
  try {
    if (fromBase64Url(s.requestHash).length != 32) return 'request_hash';
  } on LisoCryptoException {
    return 'request_hash';
  }
  if (s.decision != 'approve' && s.decision != 'deny') return 'decision';
  if (!_intIn(s.grantSeconds, agentApprovalMaxGrantSeconds)) {
    return 'grant_seconds';
  }
  if (!_intIn(s.pauseSeconds, agentApprovalMaxPauseSeconds)) {
    return 'pause_seconds';
  }
  if (s.decision == 'deny' && s.grantSeconds != 0) return 'grant_seconds';
  if (s.decision == 'approve' && s.pauseSeconds != 0) return 'pause_seconds';
  if (!_intIn(s.trustSeconds, agentApprovalMaxTrustSeconds)) {
    return 'trust_seconds';
  }
  if (s.trustSeconds != 0 && (s.decision != 'approve' || s.grantSeconds != 0)) {
    return 'trust_seconds';
  }
  if (!_intIn(s.decidedAt, _maxSafeInt)) return 'decided_at';
  return null;
}

/// signingBytes("agent_approval", statement). Throws `invalid_argument` for a statement that
/// breaks a rule.
Uint8List agentApprovalAnswerSigningBytes(AgentApprovalAnswerStatement s) {
  final err = agentApprovalStatementError(s);
  if (err != null) {
    fail(LisoErrorCode.invalidArgument, 'approval statement: $err');
  }
  return utf8Bytes(
    'liso/v2/sig/$agentApprovalSignaturePurpose\n${_canonical(s.toJson())}',
  );
}

/// Hybrid device signature (Ed25519 + ML-DSA-65, hedged) over the answer statement.
HybridSignature signAgentApprovalAnswer(
  AgentApprovalAnswerStatement s,
  Uint8List deviceSecretKey,
  Uint8List pqDeviceSecretKey, {
  bool deterministic = false,
  Uint8List? pqPublicKey,
}) => hybridSign(
  agentApprovalAnswerSigningBytes(s),
  deviceSecretKey,
  pqDeviceSecretKey,
  deterministic: deterministic,
  pqPublicKey: pqPublicKey,
);

/// True only when the statement is valid and BOTH signatures verify. Never throws.
bool verifyAgentApprovalAnswer(
  AgentApprovalAnswerStatement s,
  HybridSignature signature,
  Uint8List devicePublicKey,
  Uint8List pqDevicePublicKey,
) {
  if (agentApprovalStatementError(s) != null) return false;
  return hybridVerify(
    signature,
    agentApprovalAnswerSigningBytes(s),
    devicePublicKey,
    pqDevicePublicKey,
  );
}

/// Constant-time compare of a statement's `request_hash` with the hash of the sealed request.
bool agentApprovalRequestHashMatches(
  AgentApprovalAnswerStatement s,
  Uint8List requestHash,
) {
  try {
    return bytesEqual(fromBase64Url(s.requestHash), requestHash);
  } on LisoCryptoException {
    return false;
  }
}

// ---------------------------------------------------------------- canonical JSON (SPEC §15.1)

String _canonical(Object? value) {
  if (value == null) return 'null';
  if (value is String) return jsonEncode(value);
  if (value is bool) return value ? 'true' : 'false';
  if (value is int) {
    if (value.abs() > _maxSafeInt) {
      fail(LisoErrorCode.invalidArgument, 'canonical JSON: safe integers only');
    }
    return value.toString();
  }
  if (value is List<Object?>) return '[${value.map(_canonical).join(',')}]';
  if (value is Map<String, Object?>) {
    final keys = value.keys.toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${_canonical(value[k])}').join(',')}}';
  }
  fail(
    LisoErrorCode.invalidArgument,
    'canonical JSON: unsupported ${value.runtimeType}',
  );
}

// ---------------------------------------------------------------- stored trust (SPEC §15.12)

/// trust_key = HKDF(AMK, "liso/v2/agent-trust", 32).
Uint8List agentTrustKey(Uint8List amk) {
  requireLength(amk, 32, 'amk');
  return hkdfSha256(amk, agentTrustLabel);
}

/// mac = HMAC-SHA256(trust_key, T("liso/v2/agent-trust", account_id(16), utf8(profile),
/// utf8(policy_hash), u64(until_ms))).
Uint8List agentTrustMac(
  Uint8List trustKey, {
  required Uint8List accountId,
  required String profile,
  required String policyHash,
  required int untilMs,
}) {
  requireLength(trustKey, 32, 'trustKey');
  requireLength(accountId, 16, 'accountId');
  if (profile.isEmpty || !_intIn(untilMs, _maxSafeInt)) {
    fail(LisoErrorCode.invalidArgument, 'agent trust');
  }
  return hmacSha256(
    trustKey,
    encodeTuple([
      agentTrustLabel,
      accountId,
      utf8Bytes(profile),
      utf8Bytes(policyHash),
      u64(untilMs),
    ]),
  );
}

/// Constant-time check of a stored trust MAC. Never throws.
bool verifyAgentTrustMac(
  Uint8List trustKey,
  Uint8List mac, {
  required Uint8List accountId,
  required String profile,
  required String policyHash,
  required int untilMs,
}) {
  try {
    return bytesEqual(
      agentTrustMac(
        trustKey,
        accountId: accountId,
        profile: profile,
        policyHash: policyHash,
        untilMs: untilMs,
      ),
      mac,
    );
  } on Object {
    return false;
  }
}
