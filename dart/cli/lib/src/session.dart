// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/io.dart';
import 'package:liso_sdk/liso_sdk.dart';

import 'config.dart' show restrictPermissions;

/// Prefix of session keys printed by `liso unlock` (`ls1.` + base64url of 32 random bytes).
const String sessionPrefix = 'ls1.';

/// Encodes a 32-byte session key for `LISO_SESSION`.
String encodeSessionKey(Uint8List key) {
  if (key.length != 32) throw ArgumentError('session key must be 32 bytes');
  return '$sessionPrefix${cr.toBase64Url(key)}';
}

/// Decodes `LISO_SESSION`; null when it is not a well-formed session key.
Uint8List? decodeSessionKey(String? text) {
  if (text == null) return null;
  final t = text.trim();
  if (!t.startsWith(sessionPrefix)) return null;
  try {
    final k = cr.fromBase64Url(t.substring(sessionPrefix.length));
    return k.length == 32 ? k : null;
  } on Object {
    return null;
  }
}

/// The CLI's [SecureKeyStore].
///
/// Session design (like Bitwarden's `BW_SESSION`), built only from SPEC constructions:
///
/// - `liso unlock` opens the password slot, then asks the SDK to add a device-local
///   `biometric` slot (SPEC §4.2: `WrappedKey(wrapping_key = random 32-byte device-local key,
///   key = AMK, slot "biometric", scope account_id, kid `bkek:<device_id>`)`). The SDK stores
///   the wrapped AMK in `vault.db` and hands the random wrapping key to [writeBiometric].
/// - This store does not persist that key: it is printed once as the session key
///   (`ls1.<base64url>`) and the user supplies it through `LISO_SESSION` or `--session`.
///   [readBiometric] returns it, so `Liso.unlockWithBiometric` re-opens the vault without the
///   password. Nothing on disk can decrypt the AMK without the session key.
/// - `liso lock` removes the wrapped AMK (`disableBiometric`), so every issued session key
///   stops working. A new `liso unlock` replaces the slot, which also ends older sessions.
///
/// The device signing seed (not a vault key) is kept by [FileSecureKeyStore] in
/// `device-keys.json` with mode 0600.
class CliKeyStore implements SecureKeyStore {
  CliKeyStore(String deviceKeysPath, {Uint8List? sessionKey})
    : _plain = FileSecureKeyStore(deviceKeysPath, restrictFile: restrictPermissions),
      _session = sessionKey == null ? null : Uint8List.fromList(sessionKey);

  final FileSecureKeyStore _plain;
  Uint8List? _session;
  Uint8List? _issued;

  /// The session key the SDK generated during the last `enableBiometric`, once.
  Uint8List? takeIssuedSessionKey() {
    final k = _issued;
    _issued = null;
    if (k != null) _session = Uint8List.fromList(k);
    return k;
  }

  bool get hasSession => _session != null;

  /// Replaces the key [readBiometric] returns (agent tokens).
  void useSessionKey(Uint8List key) {
    final s = _session;
    if (s != null) cr.wipe(s);
    _session = Uint8List.fromList(key);
  }

  void wipe() {
    final s = _session;
    if (s != null) cr.wipe(s);
    _session = null;
    final i = _issued;
    if (i != null) cr.wipe(i);
    _issued = null;
  }

  @override
  Future<void> write(String key, Uint8List value) => _plain.write(key, value);

  @override
  Future<Uint8List?> read(String key) => _plain.read(key);

  @override
  Future<void> delete(String key) => _plain.delete(key);

  @override
  Future<bool> get supportsBiometric async => true;

  /// The CLI session slot has no device passcode variant.
  @override
  Future<bool> get supportsDeviceCredential async => false;

  @override
  Future<void> writeBiometric(
    String key,
    Uint8List value, {
    bool allowDeviceCredential = false,
  }) async {
    _issued = Uint8List.fromList(value);
  }

  @override
  Future<Uint8List?> readBiometric(
    String key, {
    String? reason,
    bool allowDeviceCredential = false,
  }) async {
    final s = _session;
    return s == null ? null : Uint8List.fromList(s);
  }

  @override
  Future<void> deleteBiometric(
    String key, {
    bool allowDeviceCredential = false,
  }) async {}
}

/// Whether [key] opens this device's session slot (no network, no state change).
bool sessionOpens(StoredAccount acc, Uint8List key) {
  final wrapped = acc.biometricWrappedAmk;
  if (wrapped == null) return false;
  try {
    final amk = cr.unwrapKey(
      wrappingKey: key,
      wrapped: cr.fromBase64Url(wrapped),
      slotType: cr.slotBiometric,
      scopeId: cr.uuidToBytes(acc.accountId),
    );
    cr.wipe(amk);
    return true;
  } on Object {
    return false;
  }
}

/// Short fingerprint of a wrapped session slot (binds `session.json` to one `liso unlock`).
String slotFingerprint(String wrapped) =>
    cr.toBase64Url(cr.sha256(cr.utf8Bytes(wrapped))).substring(0, 22);

/// Writes [text] to [path] through a 0600 temp file and an atomic rename.
void writePrivateFile(String path, String text) {
  final tmp = File('$path.tmp');
  if (tmp.existsSync()) tmp.deleteSync();
  tmp.createSync(recursive: true);
  restrictPermissions(tmp.path);
  tmp.writeAsStringSync(text, flush: true);
  tmp.renameSync(path);
  restrictPermissions(path);
}

// ---------------------------------------------------------------- human session expiry

/// `session.json`: when the current human session (`liso unlock`) was issued and last used.
/// It holds no key material, only a fingerprint of the wrapped slot it describes.
class HumanSessionMeta {
  HumanSessionMeta({
    required this.slot,
    required this.issuedAt,
    required this.lastUsedAt,
  });

  final String slot;
  final int issuedAt;
  int lastUsedAt;

  static HumanSessionMeta? load(String path) {
    try {
      final j = jsonDecode(File(path).readAsStringSync());
      if (j is! Map<String, Object?>) return null;
      return HumanSessionMeta(
        slot: j['slot']! as String,
        issuedAt: (j['issued_at']! as num).toInt(),
        lastUsedAt: (j['last_used_at']! as num).toInt(),
      );
    } on Object {
      return null;
    }
  }

  void save(String path) => writePrivateFile(
    path,
    jsonEncode({
      'v': 1,
      'slot': slot,
      'issued_at': issuedAt,
      'last_used_at': lastUsedAt,
    }),
  );

  /// Why the session has expired at [now], or null while it is valid.
  String? expiredReason(
    int now, {
    required int? absoluteSeconds,
    required int? idleSeconds,
  }) {
    if (absoluteSeconds != null &&
        absoluteSeconds > 0 &&
        now - issuedAt > absoluteSeconds * 1000) {
      return 'the session is older than ${_human(absoluteSeconds)}';
    }
    if (idleSeconds != null &&
        idleSeconds > 0 &&
        now - lastUsedAt > idleSeconds * 1000) {
      return 'the session was idle for more than ${_human(idleSeconds)}';
    }
    return null;
  }
}

String _human(int s) => s % 3600 == 0
    ? '${s ~/ 3600}h'
    : s % 60 == 0
    ? '${s ~/ 60}m'
    : '${s}s';

// ---------------------------------------------------------------- agent tokens

/// Prefix of agent tokens for `liso mcp` (`la1.<id>.<base64url of 32 random bytes>`).
const String agentTokenPrefix = 'la1.';

final RegExp _agentTokenRe = RegExp(
  r'^la1\.([A-Za-z0-9_-]{11})\.([A-Za-z0-9_-]{43})$',
);

/// Matches an agent token anywhere in a text (output scanning).
final RegExp agentTokenPattern = RegExp(
  r'la1\.[A-Za-z0-9_-]{11}\.[A-Za-z0-9_-]{43}',
);

class AgentToken {
  AgentToken(this.id, this.key);
  final String id;
  final Uint8List key;

  String encode() => '$agentTokenPrefix$id.${cr.toBase64Url(key)}';
}

/// Whether [text] looks like an agent token (used to give a clear refusal in human commands).
bool looksLikeAgentToken(String? text) =>
    text != null && text.trim().startsWith(agentTokenPrefix);

AgentToken? decodeAgentToken(String? text) {
  if (text == null) return null;
  final m = _agentTokenRe.firstMatch(text.trim());
  if (m == null) return null;
  try {
    final k = cr.fromBase64Url(m.group(2)!);
    return k.length == 32 ? AgentToken(m.group(1)!, k) : null;
  } on Object {
    return null;
  }
}

/// One agent slot in `agents.json`: the AMK wrapped under the agent token's key.
///
/// The slot is a SPEC §4.2 `biometric` slot (device-local wrapping key, AMK, scope account_id)
/// with kid `agent:<id>:<expires unix seconds>:<profile policy hash>`. The kid is authenticated
/// by the AEAD, so editing the expiry or the profile binding in the file breaks the unwrap.
class AgentSlot {
  AgentSlot({
    required this.id,
    required this.profile,
    required this.policy,
    required this.createdAt,
    required this.expiresAt,
    required this.wrapped,
  });

  factory AgentSlot.fromJson(Map<String, Object?> j) => AgentSlot(
    id: j['id']! as String,
    profile: j['profile']! as String,
    policy: j['policy']! as String,
    createdAt: (j['created_at']! as num).toInt(),
    expiresAt: (j['expires_at']! as num).toInt(),
    wrapped: j['wrapped']! as String,
  );

  final String id;
  final String profile;

  /// [McpProfile.policyHash] when the token was made; a changed profile invalidates it.
  final String policy;
  final int createdAt;
  final int expiresAt;
  final String wrapped;

  static String kidFor(String id, int expiresAt, String policy) =>
      'agent:$id:${expiresAt ~/ 1000}:$policy';

  bool expired(int now) => now >= expiresAt;

  Map<String, Object?> toJson() => {
    'id': id,
    'profile': profile,
    'policy': policy,
    'created_at': createdAt,
    'expires_at': expiresAt,
    'wrapped': wrapped,
  };

  /// Listing form (no wrapped key).
  Map<String, Object?> toPublicJson() => {
    'id': id,
    'profile': profile,
    'created_at': createdAt,
    'expires_at': expiresAt,
  };

  /// Creates a slot for [amk]; returns the slot and the token to hand to the MCP client.
  static (AgentSlot, AgentToken) create({
    required String accountId,
    required Uint8List amk,
    required String profile,
    required String policy,
    required int now,
    required Duration ttl,
  }) {
    final id = cr.toBase64Url(cr.randomBytes(8));
    final key = cr.generateKey();
    final expiresAt = now + ttl.inMilliseconds;
    final wrapped = cr.wrapKey(
      wrappingKey: key,
      key: amk,
      kid: kidFor(id, expiresAt, policy),
      slotType: cr.slotBiometric,
      scopeId: cr.uuidToBytes(accountId),
    );
    return (
      AgentSlot(
        id: id,
        profile: profile,
        policy: policy,
        createdAt: now,
        expiresAt: expiresAt,
        wrapped: cr.toBase64Url(wrapped),
      ),
      AgentToken(id, key),
    );
  }

  /// Unwraps the AMK with [token] after checking that the authenticated kid matches this
  /// entry. Throws [StateError] with a user-facing reason.
  Uint8List open(String accountId, AgentToken token) {
    final bytes = cr.fromBase64Url(wrapped);
    final kid = cr.parseWrappedKeyHeader(bytes).kid;
    if (kid != kidFor(id, expiresAt, policy) || token.id != id) {
      throw StateError('the agent slot was modified');
    }
    try {
      return cr.unwrapKey(
        wrappingKey: token.key,
        wrapped: bytes,
        slotType: cr.slotBiometric,
        scopeId: cr.uuidToBytes(accountId),
      );
    } on Object {
      throw StateError('the agent token does not match its slot');
    }
  }
}

/// `agents.json` (mode 0600): agent slots made by `liso mcp token create`. Expired entries are
/// dropped whenever the file is read and written back.
class AgentRegistry {
  AgentRegistry(this.path);

  final String path;

  List<AgentSlot> load() {
    final f = File(path);
    if (!f.existsSync()) return [];
    try {
      final j = jsonDecode(f.readAsStringSync());
      final list = j is Map<String, Object?> ? j['agents'] : null;
      if (list is! List) return [];
      return [
        for (final e in list)
          if (e is Map<String, Object?>) AgentSlot.fromJson(e),
      ];
    } on Object {
      return [];
    }
  }

  void save(List<AgentSlot> slots) {
    if (slots.isEmpty) {
      clear();
      return;
    }
    writePrivateFile(
      path,
      const JsonEncoder.withIndent('  ').convert({
        'v': 1,
        'agents': [for (final s in slots) s.toJson()],
      }),
    );
  }

  /// Removes expired slots; returns what is left.
  List<AgentSlot> prune(int now) {
    final all = load();
    final live = [
      for (final s in all)
        if (!s.expired(now)) s,
    ];
    if (live.length != all.length) save(live);
    return live;
  }

  /// Removes every slot matching [test]; returns how many were removed.
  int revoke(bool Function(AgentSlot) test) {
    final all = load();
    final keep = [
      for (final s in all)
        if (!test(s)) s,
    ];
    if (keep.length != all.length) save(keep);
    return all.length - keep.length;
  }

  void clear() {
    final f = File(path);
    if (f.existsSync()) f.deleteSync();
  }
}
