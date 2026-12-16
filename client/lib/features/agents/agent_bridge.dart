// SPDX-License-Identifier: AGPL-3.0-only
// The desktop app's side of the `liso` CLI approval protocol (dart/cli/README.md, "Desktop app
// approval protocol"): a Unix socket (macOS, Linux) or a loopback TCP port found through a
// private endpoint file (Windows) that `liso mcp` / `liso serve` connect to when an agent call
// needs the user's OK, plus read-only views of the CLI's profiles, agent tokens and audit log.
//
// Kept free of Flutter so it can be unit tested. Nothing here reads a secret value: the request
// carries item titles and the reason, never the secret, and agents.json is read without its
// wrapped keys.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;

import 'win_acl_stub.dart' if (dart.library.ffi) 'win_acl_ffi.dart' as win;

// `package:path` is not a direct dependency of the client.
String _join(String a, [String? b, String? c, String? d]) =>
    [a, ?b, ?c, ?d].join(Platform.pathSeparator);

String _dirname(String path) {
  final i = path.lastIndexOf(Platform.pathSeparator);
  return i <= 0
      ? (i == 0 ? Platform.pathSeparator : '.')
      : path.substring(0, i);
}

/// The CLI's config directory (same rules as `defaultConfigDir` in dart/cli).
///
/// In the sandboxed macOS app, HOME points into the app container; the CLI's folder is under
/// the real home, which the app can open only after the user picks it.
String cliConfigDir(Map<String, String> env) {
  final o = env['LISO_CONFIG_DIR'];
  if (o != null && o.isNotEmpty) return o;
  if (Platform.isWindows) {
    final appData =
        env['APPDATA'] ??
        _join(env['USERPROFILE'] ?? '.', 'AppData', 'Roaming');
    return _join(appData, 'liso');
  }
  var home = env['HOME'] ?? '.';
  final container = home.indexOf('/Library/Containers/');
  if (container > 0) home = home.substring(0, container);
  if (Platform.isMacOS) {
    return _join(home, 'Library', 'Application Support', 'liso');
  }
  final xdg = env['XDG_CONFIG_HOME'];
  return _join(
    xdg != null && xdg.isNotEmpty ? xdg : _join(home, '.config'),
    'liso',
  );
}

String _winJoin(List<String> parts) => parts.join(r'\');

/// Where the pairing key and the approval endpoint live (same rules as `approvalDirFor` in
/// dart/cli): `%LOCALAPPDATA%\Liso` on Windows with the default CLI folder, else the CLI folder.
String approvalDirFor(
  String configDir,
  Map<String, String> env, {
  bool? windows,
}) {
  final win = windows ?? Platform.isWindows;
  final local = env['LOCALAPPDATA'];
  final custom = env['LISO_CONFIG_DIR'];
  if (!win ||
      local == null ||
      local.isEmpty ||
      (custom != null && custom.isNotEmpty)) {
    return configDir;
  }
  final appData =
      env['APPDATA'] ??
      _winJoin([env['USERPROFILE'] ?? '.', 'AppData', 'Roaming']);
  String norm(String x) => x.replaceAll('/', r'\').toLowerCase();
  if (norm(configDir) != norm(_winJoin([appData, 'liso']))) return configDir;
  return _winJoin([local, 'Liso']);
}

/// Where the CLI looks for the app (same rules as `DesktopIpcApprover.defaultSocketPath`): the
/// Unix socket on macOS and Linux, the loopback endpoint file on Windows.
String approvalSocketPath(
  String configDir,
  Map<String, String> env, {
  bool? windows,
}) {
  final o = env['LISO_APPROVAL_SOCKET'];
  if (o != null && o.isNotEmpty) return o;
  if (windows ?? Platform.isWindows) {
    return _winJoin([
      approvalDirFor(configDir, env, windows: true),
      'run',
      'approval-endpoint.json',
    ]);
  }
  final xdg = env['XDG_RUNTIME_DIR'];
  if (Platform.isLinux && xdg != null && xdg.isNotEmpty) {
    return _join(xdg, 'liso', 'approval.sock');
  }
  return _join(configDir, 'run', 'approval.sock');
}

/// Length of the pairing key written by `liso mcp link-app`.
const int approvalKeyLength = 32;

/// Decodes a pairing key (base64url, as in `approval-link.key` or `link-app --print`).
Uint8List? parseApprovalKey(String text) {
  try {
    final k = cr.fromBase64Url(text.trim());
    return k.length == approvalKeyLength ? k : null;
  } on Object {
    return null;
  }
}

/// Reads `approval-link.key` from the CLI folder (Windows: `%LOCALAPPDATA%\Liso`), or null.
Uint8List? readApprovalKeyFile(String configDir, [Map<String, String>? env]) {
  try {
    final f = File(
      _join(
        approvalDirFor(configDir, env ?? Platform.environment),
        'approval-link.key',
      ),
    );
    return f.existsSync() ? parseApprovalKey(f.readAsStringSync()) : null;
  } on Object {
    return null;
  }
}

/// Writes `approval-link.key` with owner-only permissions (0600 on POSIX) so the CLI and
/// desktop app share the same HMAC pairing key without requiring a separate `liso mcp link-app`.
void writeApprovalKeyFile(
  String configDir,
  Uint8List key, [
  Map<String, String>? env,
]) {
  final dirPath = approvalDirFor(configDir, env ?? Platform.environment);
  final dir = Directory(dirPath);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['700', dirPath]);
      } on Object {
        // best effort
      }
    }
  }
  final path = _join(dirPath, 'approval-link.key');
  final f = File(path)..writeAsStringSync('', flush: true);
  if (!Platform.isWindows) {
    try {
      Process.runSync('chmod', ['600', path]);
    } on Object {
      // best effort
    }
  }
  f.writeAsStringSync('${cr.toBase64Url(key)}\n', flush: true);
}

/// The text the CLI MACs in a request.
Uint8List approvalRequestMacInput(
  String requestId,
  String nonce,
  String action,
  String? itemId,
  String? field,
) => cr.utf8Bytes(
  'liso.approval.request.v1\n$requestId\n$nonce\n$action\n${itemId ?? ''}\n${field ?? ''}',
);

/// The text the app MACs in its answer. A "Trust this agent" answer (`trustSeconds` > 0) uses
/// the v2 text, which also binds the trust (same as `dart/cli`).
Uint8List approvalResponseMacInput(
  String requestId,
  String nonce,
  String decision,
  int grantSeconds, {
  int trustSeconds = 0,
}) => trustSeconds > 0
    ? cr.utf8Bytes(
        'liso.approval.response.v2\n$requestId\n$nonce\n$decision\n$grantSeconds\n$trustSeconds',
      )
    : cr.utf8Bytes(
        'liso.approval.response.v1\n$requestId\n$nonce\n$decision\n$grantSeconds',
      );

/// The text the app MACs to prove it holds the pairing key before the CLI sends a request over
/// the loopback transport (Windows).
Uint8List approvalHelloMacInput(String challenge) =>
    cr.utf8Bytes('liso.approval.hello.v1\n$challenge');

/// The hello answer for one CLI challenge line, or null when the line is not a hello.
String? approvalHelloLine(String line, Uint8List key) {
  Object? j;
  try {
    j = jsonDecode(line);
  } on FormatException {
    return null;
  }
  if (j is! Map<String, Object?> ||
      j['v'] != 1 ||
      j['type'] != 'liso.approval.hello') {
    return null;
  }
  final c = j['challenge'];
  if (c is! String ||
      c.length < 16 ||
      c.length > 128 ||
      !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(c)) {
    return null;
  }
  return jsonEncode({
    'v': 1,
    'type': 'liso.approval.hello',
    'mac': cr.toBase64Url(cr.hmacSha256(key, approvalHelloMacInput(c))),
  });
}

final RegExp _unsafeAgentChars = RegExp(
  r'[\u0000-\u001f\u007f-\u009f\u061c\u200b-\u200f\u2028-\u202e\u2060-\u2069\ufeff]',
);

/// Agent-supplied text made safe to show: control, bidi and zero-width characters become
/// spaces, and the result is cut to [max] characters (with an ellipsis). Null for anything
/// that is not a non-empty string. Running it twice gives the same result.
String? sanitizeAgentText(Object? v, [int max = 200]) {
  if (v is! String || v.isEmpty) return null;
  final clean = v.replaceAll(_unsafeAgentChars, ' ');
  if (clean.trim().isEmpty) return null;
  if (clean.length <= max) return clean;
  return '${clean.substring(0, max)}…';
}

/// What an agent asked for (from a MAC-checked request).
class ApprovalRequestInfo {
  ApprovalRequestInfo({
    required this.requestId,
    required this.nonce,
    required this.action,
    required this.tool,
    required this.profile,
    required this.receivedAt,
    required this.timeout,
    this.clientName,
    this.clientVersion,
    this.itemId,
    this.itemTitle,
    this.vault,
    this.folder,
    this.field,
    this.reason,
    this.detail,
    this.maxTrustSeconds = 0,
  });

  final String requestId;
  final String nonce;

  /// Longest "Trust this agent" the CLI honors for this request (0: not offered).
  final int maxTrustSeconds;

  /// read, write, create, delete, share, exec or external.
  final String action;
  final String tool;
  final String profile;
  final String? clientName;
  final String? clientVersion;
  final String? itemId;
  final String? itemTitle;
  final String? vault;
  final String? folder;
  final String? field;

  /// The agent's own words: untrusted, shown as quoted text.
  final String? reason;

  /// Extra context such as the command for run_with_secrets.
  final String? detail;
  final DateTime receivedAt;
  final Duration timeout;

  DateTime get expiresAt => receivedAt.add(timeout);

  /// Actions the app may grant for a while (the CLI only honors grants for these).
  /// Item-less requests (such as `decrypt_text` and `health_report`) are always approve-once.
  bool get grantable =>
      (action == 'read' || action == 'write') &&
      itemId != null &&
      itemId!.isNotEmpty;

  static String? _s(Object? v, [int max = 200]) => sanitizeAgentText(v, max);

  /// Parses and authenticates one request line; null when it is malformed or its MAC is wrong.
  static ApprovalRequestInfo? parse(
    String line,
    Uint8List key, {
    DateTime? now,
  }) {
    Object? j;
    try {
      j = jsonDecode(line);
    } on FormatException {
      return null;
    }
    if (j is! Map<String, Object?> ||
        j['v'] != 1 ||
        j['type'] != 'liso.approval.request') {
      return null;
    }
    final id = j['request_id'];
    final nonce = j['nonce'];
    final action = j['action'];
    final mac = j['mac'];
    final item = j['item'] is Map<String, Object?>
        ? j['item']! as Map<String, Object?>
        : const <String, Object?>{};
    final client = j['client'] is Map<String, Object?>
        ? j['client']! as Map<String, Object?>
        : const <String, Object?>{};
    if (id is! String ||
        nonce is! String ||
        action is! String ||
        mac is! String ||
        id.length > 64 ||
        nonce.length > 64) {
      return null;
    }
    final itemId = item['id'] is String ? item['id']! as String : null;
    final field = j['field'] is String ? j['field']! as String : null;
    Uint8List got;
    try {
      got = cr.fromBase64Url(mac);
    } on Object {
      return null;
    }
    final want = cr.hmacSha256(
      key,
      approvalRequestMacInput(id, nonce, action, itemId, field),
    );
    if (!cr.bytesEqual(got, want)) return null;
    const actions = {
      'read',
      'write',
      'create',
      'delete',
      'share',
      'exec',
      'external',
    };
    if (!actions.contains(action)) return null;
    final mt = j['max_trust_seconds'];
    final maxTrust =
        mt is int &&
            mt > 0 &&
            mt <= 86400 &&
            const {'read', 'write', 'create'}.contains(action)
        ? mt
        : 0;
    final ms = j['timeout_ms'];
    final timeout = Duration(
      milliseconds: (ms is int ? ms : 120000).clamp(1000, 600000),
    );
    return ApprovalRequestInfo(
      requestId: id,
      nonce: nonce,
      action: action,
      tool: _s(j['tool'], 60) ?? '?',
      profile: _s(j['profile'], 60) ?? '?',
      clientName: _s(client['name'], 60),
      clientVersion: _s(client['version'], 40),
      itemId: itemId,
      itemTitle: _s(item['title']),
      vault: _s(item['vault'], 80),
      folder: _s(item['folder'], 80),
      field: _s(field, 80),
      reason: _s(j['reason'], 300),
      detail: _s(j['detail'], 300),
      receivedAt: now ?? DateTime.now(),
      timeout: timeout,
      maxTrustSeconds: maxTrust,
    );
  }
}

/// The answer line for [r], MACed under [key].
String approvalResponseLine(
  ApprovalRequestInfo r,
  Uint8List key, {
  required bool approve,
  int grantSeconds = 0,
  int trustSeconds = 0,
}) {
  final decision = approve ? 'approve' : 'deny';
  final trust = approve ? trustSeconds.clamp(0, r.maxTrustSeconds) : 0;
  final secs = approve && r.grantable && trust == 0 ? grantSeconds : 0;
  final mac = cr.toBase64Url(
    cr.hmacSha256(
      key,
      approvalResponseMacInput(
        r.requestId,
        r.nonce,
        decision,
        secs,
        trustSeconds: trust,
      ),
    ),
  );
  return jsonEncode({
    'v': 1,
    'type': 'liso.approval.response',
    'request_id': r.requestId,
    'nonce': r.nonce,
    'decision': decision,
    'grant_seconds': secs,
    if (trust > 0) 'trust_seconds': trust,
    'mac': mac,
  });
}

/// A request waiting for the user, with the connection to answer on.
class PendingApproval {
  PendingApproval._(this.info, this._socket, this._key);
  final ApprovalRequestInfo info;
  final Socket _socket;
  final Uint8List _key;
  bool _done = false;

  bool get done => _done;

  Future<void> _answer(
    bool approve,
    int grantSeconds, {
    int trustSeconds = 0,
  }) async {
    if (_done) return;
    _done = true;
    try {
      _socket.write(
        '${approvalResponseLine(info, _key, approve: approve, grantSeconds: grantSeconds, trustSeconds: trustSeconds)}\n',
      );
      await _socket.flush();
    } on Object {
      // the CLI gave up (timeout) or exited
    } finally {
      _socket.destroy();
    }
  }

  void _drop() {
    _done = true;
    _socket.destroy();
  }
}

/// Where the app listens for the CLI. [UnixApprovalEndpoint] on macOS and Linux,
/// [LoopbackApprovalEndpoint] on Windows (dart:io has no Unix sockets there).
abstract interface class ApprovalEndpoint {
  /// The socket or endpoint-file path (shown on the AI Agents page).
  String get path;

  /// The CLI sends a hello challenge first and the app must prove it holds the key
  /// ([approvalHelloLine]) before the request.
  bool get handshake;

  /// Starts listening; the stream yields one socket per CLI connection.
  Future<Stream<Socket>> bind();

  /// Stops listening and removes the socket or endpoint file.
  Future<void> close();
}

/// The loopback endpoint file beside the Unix socket [socketPath] (the CLI's
/// `loopbackEndpointName`), used on macOS when the sandbox refuses the socket.
String loopbackEndpointPath(String socketPath) =>
    _join(_dirname(socketPath), 'approval-endpoint.json');

/// The endpoint for this platform at [path] (see [approvalSocketPath]).
ApprovalEndpoint approvalEndpointFor(String path) => Platform.isWindows
    ? LoopbackApprovalEndpoint(path)
    : UnixApprovalEndpoint(path);

/// A Unix domain socket (directory 0700, socket 0600).
class UnixApprovalEndpoint implements ApprovalEndpoint {
  UnixApprovalEndpoint(this.path);

  @override
  final String path;
  ServerSocket? _server;

  @override
  bool get handshake => false;

  @override
  Future<Stream<Socket>> bind() async {
    if (Platform.isWindows) {
      throw UnsupportedError('Unix sockets need macOS or Linux');
    }
    final dir = Directory(_dirname(path));
    await dir.create(recursive: true);
    await _chmod('700', dir.path);
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.unixDomainSock) {
      // a stale socket from a previous run (or a second app window: it loses the socket)
      File(path).deleteSync();
    } else if (type != FileSystemEntityType.notFound) {
      throw FileSystemException('not a socket; refusing to replace', path);
    }
    final s = await ServerSocket.bind(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    await _chmod('600', path);
    return _server = s;
  }

  static Future<void> _chmod(String mode, String path) async {
    final r = await Process.run('chmod', [mode, path]);
    if (r.exitCode != 0) {
      throw FileSystemException('chmod $mode failed', path);
    }
  }

  @override
  Future<void> close() async {
    final s = _server;
    _server = null;
    await s?.close();
    try {
      if (FileSystemEntity.typeSync(path, followLinks: false) ==
          FileSystemEntityType.unixDomainSock) {
        File(path).deleteSync();
      }
    } on Object {
      // already gone
    }
  }
}

/// Loopback TCP for Windows: listens on 127.0.0.1 at a random port and writes
/// `{"v":1,"port":N,"pid":P}` to the endpoint file at [path]. The file and its directory are
/// made private to the user (owner and a protected DACL with only the user's SID; the CLI
/// checks this), and the CLI connects only after the app proves it holds the pairing key (the
/// hello). [restrict] replaces the ACL call in tests.
class LoopbackApprovalEndpoint implements ApprovalEndpoint {
  LoopbackApprovalEndpoint(
    this.path, {
    bool Function(String path, {bool directory})? restrict,
  }) : _restrict = restrict ?? _defaultRestrict;

  @override
  final String path;
  final bool Function(String path, {bool directory}) _restrict;
  ServerSocket? _server;

  static bool _defaultRestrict(String path, {bool directory = false}) {
    if (Platform.isWindows) {
      return win.restrictToCurrentUser(path, directory: directory);
    }
    return Process.runSync('chmod', [
          directory ? '700' : '600',
          path,
        ]).exitCode ==
        0;
  }

  @override
  bool get handshake => true;

  @override
  Future<Stream<Socket>> bind() async {
    final dir = Directory(_dirname(path));
    await dir.create(recursive: true);
    if (!_restrict(dir.path, directory: true)) {
      throw FileSystemException('could not make the folder private', dir.path);
    }
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw FileSystemException('not a file; refusing to replace', path);
    }
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final tmp = File('$path.tmp');
      if (tmp.existsSync()) tmp.deleteSync();
      tmp.createSync();
      if (!_restrict(tmp.path)) {
        tmp.deleteSync();
        throw FileSystemException('could not make the file private', path);
      }
      // a second app instance replaces the file (and takes over, as with the socket)
      tmp.writeAsStringSync(
        jsonEncode({'v': 1, 'port': s.port, 'pid': pid}),
        flush: true,
      );
      tmp.renameSync(path);
    } on Object {
      await s.close();
      rethrow;
    }
    return _server = s;
  }

  @override
  Future<void> close() async {
    final s = _server;
    _server = null;
    if (s == null) return;
    final port = s.port;
    await s.close();
    try {
      // only our own file: another instance may have taken over
      final j = jsonDecode(File(path).readAsStringSync());
      if (j is Map<String, Object?> && j['port'] == port) {
        File(path).deleteSync();
      }
    } on Object {
      // already gone
    }
  }
}

/// Listens on the approval endpoint and keeps the requests that pass the MAC check.
class ApprovalServer {
  ApprovalServer({
    String? socketPath,
    ApprovalEndpoint? endpoint,
    required Uint8List key,
    DateTime Function()? now,
  }) : assert(socketPath != null || endpoint != null),
       endpoint = endpoint ?? approvalEndpointFor(socketPath!),
       _key = Uint8List.fromList(key),
       _now = now ?? DateTime.now;

  final ApprovalEndpoint endpoint;
  final Uint8List _key;
  final DateTime Function() _now;
  StreamSubscription<Socket>? _accept;
  final List<PendingApproval> _pending = [];
  final _changes = StreamController<List<PendingApproval>>.broadcast();
  Timer? _sweep;

  /// Longest grant the CLI accepts from the app ("Approve for 15 min").
  static const int grantSeconds = 15 * 60;

  /// Largest request line accepted.
  static const int maxLine = 64 * 1024;

  String get socketPath => endpoint.path;
  bool get running => _accept != null;
  List<PendingApproval> get pending => List.unmodifiable(_pending);
  Stream<List<PendingApproval>> get changes => _changes.stream;

  /// Creates the endpoint (private to the user) and starts accepting.
  Future<void> start() async {
    if (_accept != null) return;
    final connections = await endpoint.bind();
    _accept = connections.listen(_onConnection, onError: (Object _) {});
    _sweep = Timer.periodic(const Duration(seconds: 1), (_) => _expire());
  }

  void _onConnection(Socket socket) {
    var buf = BytesBuilder(copy: false);
    late StreamSubscription<Uint8List> sub;
    PendingApproval? entry;
    var helloDone = !endpoint.handshake;
    final deadline = Timer(const Duration(seconds: 10), () {
      if (entry == null) socket.destroy();
    });
    sub = socket.listen(
      (chunk) {
        if (entry != null) return;
        buf.add(chunk);
        while (entry == null) {
          final bytes = buf.toBytes();
          final nl = bytes.indexOf(10);
          if (nl < 0) {
            if (bytes.length > maxLine) socket.destroy();
            return;
          }
          String line;
          try {
            line = utf8.decode(bytes.sublist(0, nl));
          } on FormatException {
            socket.destroy();
            return;
          }
          buf = BytesBuilder(copy: false)..add(bytes.sublist(nl + 1));
          if (!helloDone) {
            final hello = approvalHelloLine(line, _key);
            if (hello == null) {
              socket.destroy();
              return;
            }
            helloDone = true;
            socket.write('$hello\n');
            continue;
          }
          deadline.cancel();
          final info = ApprovalRequestInfo.parse(line, _key, now: _now());
          if (info == null) {
            // not from a linked CLI: say nothing
            socket.destroy();
            return;
          }
          entry = PendingApproval._(info, socket, _key);
          _pending.add(entry!);
          _emit();
        }
      },
      onDone: () {
        deadline.cancel();
        final e = entry;
        if (e != null && !e.done) {
          e._drop();
          _pending.remove(e);
          _emit();
        }
        unawaited(sub.cancel());
      },
      onError: (Object _) => socket.destroy(),
      cancelOnError: true,
    );
  }

  void _expire() {
    final now = _now();
    final gone = [
      for (final e in _pending)
        if (now.isAfter(e.info.expiresAt)) e,
    ];
    if (gone.isEmpty) return;
    for (final e in gone) {
      e._drop();
      _pending.remove(e);
    }
    _emit();
  }

  void _emit() {
    if (!_changes.isClosed) _changes.add(pending);
  }

  /// Approves [e] once, or for [ApprovalServer.grantSeconds] when [forAWhile] (reads and
  /// changes only).
  Future<void> approve(PendingApproval e, {bool forAWhile = false}) async {
    _pending.remove(e);
    _emit();
    await e._answer(true, forAWhile ? grantSeconds : 0);
  }

  Future<void> deny(PendingApproval e) async {
    _pending.remove(e);
    _emit();
    await e._answer(false, 0);
  }

  /// Approves [e] and trusts its agent profile for [seconds] ("Trust this agent"), capped by
  /// what the CLI offered.
  Future<void> trust(PendingApproval e, int seconds) async {
    _pending.remove(e);
    _emit();
    await e._answer(true, 0, trustSeconds: seconds);
  }

  /// Stops listening, denies what is still pending and removes the socket or endpoint file.
  Future<void> stop() async {
    _sweep?.cancel();
    _sweep = null;
    for (final e in List.of(_pending)) {
      await e._answer(false, 0);
    }
    _pending.clear();
    _emit();
    await _accept?.cancel();
    _accept = null;
    await endpoint.close();
  }

  Future<void> dispose() async {
    await stop();
    await _changes.close();
  }
}

/// An MCP profile from the CLI's config.json (scope and permissions only).
class AgentProfileInfo {
  AgentProfileInfo({
    required this.name,
    required this.permissions,
    required this.approval,
    required this.vaults,
    required this.folders,
    required this.tags,
  });
  final String name;
  final List<String> permissions;

  /// each, first-use, writes or none (profiles saved before modes existed: each).
  final String approval;
  final List<String> vaults;
  final List<String> folders;
  final List<String> tags;
}

/// An agent token slot (agents.json) without its wrapped key.
class AgentTokenInfo {
  AgentTokenInfo({
    required this.id,
    required this.profile,
    required this.createdAt,
    required this.expiresAt,
  });
  final String id;
  final String profile;
  final DateTime createdAt;
  final DateTime expiresAt;
  bool expired(DateTime now) => now.isAfter(expiresAt);
}

/// One line of the CLI's audit log.
class AgentAuditEntry {
  AgentAuditEntry({
    required this.time,
    required this.event,
    this.tool,
    this.profile,
    this.client,
    this.outcome,
    this.approver,
  });
  final DateTime time;
  final String event;
  final String? tool;
  final String? profile;
  final String? client;
  final String? outcome;
  final String? approver;
}

/// What the AI Agents screen shows from the CLI folder.
/// An active "Trust this agent" record from the CLI's `agents.json` (shown, never trusted: the
/// CLI checks its MAC before honoring it).
class AgentTrustInfo {
  AgentTrustInfo({
    required this.profile,
    required this.until,
    required this.by,
  });
  final String profile;
  final DateTime until;
  final String by;
}

class AgentCliSnapshot {
  AgentCliSnapshot({
    required this.profiles,
    required this.tokens,
    required this.audit,
    this.trusts = const [],
  });
  final List<AgentProfileInfo> profiles;
  final List<AgentTokenInfo> tokens;

  /// Active trusts, soonest to end first.
  final List<AgentTrustInfo> trusts;

  /// Newest first.
  final List<AgentAuditEntry> audit;
}

List<String> _strings(Object? v) => [
  if (v is List)
    for (final x in v)
      if (x is String) x,
];

/// Reads profiles, token slots and the last [auditLines] audit entries; missing files read as
/// empty. Throws [FileSystemException] when the folder cannot be opened (sandbox).
AgentCliSnapshot readCliSnapshot(String configDir, {int auditLines = 50}) {
  Directory(configDir).listSync(); // throws when the sandbox blocks the folder
  final profiles = <AgentProfileInfo>[];
  final config = File(_join(configDir, 'config.json'));
  if (config.existsSync()) {
    try {
      final j = jsonDecode(config.readAsStringSync());
      final mcp = j is Map<String, Object?> ? j['mcp'] : null;
      final prof = mcp is Map<String, Object?> ? mcp['profiles'] : null;
      if (prof is Map<String, Object?>) {
        for (final e in prof.entries) {
          final v = e.value;
          if (v is! Map<String, Object?>) continue;
          bool b(String k, {bool or = false}) =>
              v[k] is bool ? v[k]! as bool : or;
          profiles.add(
            AgentProfileInfo(
              name: e.key,
              permissions: [
                if (b('read', or: true)) 'read',
                if (b('write')) 'write',
                if (b('delete')) 'delete',
                if (b('files')) 'files',
                if (b('share')) 'share',
                if (b('exec')) 'exec',
              ],
              approval: switch (v['approval']) {
                'first-use' => 'first-use',
                'writes' => 'writes',
                'none' => 'none',
                _ => 'each',
              },
              vaults: _strings(v['vaults']),
              folders: _strings(v['folders']),
              tags: _strings(v['tags']),
            ),
          );
        }
      }
    } on FormatException {
      // unreadable config: show nothing
    }
  }
  profiles.sort((a, b) => a.name.compareTo(b.name));
  final tokens = <AgentTokenInfo>[];
  final agents = File(_join(configDir, 'agents.json'));
  if (agents.existsSync()) {
    try {
      final j = jsonDecode(agents.readAsStringSync());
      final list = j is Map<String, Object?> ? j['agents'] : null;
      if (list is List) {
        for (final s in list) {
          if (s is! Map<String, Object?>) continue;
          final id = s['id'];
          final prof = s['profile'];
          final c = s['created_at'];
          final x = s['expires_at'];
          if (id is! String || prof is! String || c is! num || x is! num) {
            continue;
          }
          tokens.add(
            AgentTokenInfo(
              id: id,
              profile: prof,
              createdAt: DateTime.fromMillisecondsSinceEpoch(c.toInt()),
              expiresAt: DateTime.fromMillisecondsSinceEpoch(x.toInt()),
            ),
          );
        }
      }
    } on FormatException {
      // ignore
    }
  }
  tokens.sort((a, b) => b.createdAt.compareTo(a.createdAt));
  final trusts = _readTrusts(agents);
  final audit = <AgentAuditEntry>[];
  final log = File(_join(configDir, 'audit.jsonl'));
  if (log.existsSync()) {
    final lines = log.readAsLinesSync();
    for (final l in lines.reversed.take(auditLines)) {
      try {
        final j = jsonDecode(l);
        if (j is! Map<String, Object?>) continue;
        final ts = j['ts'];
        final ev = j['event'];
        if (ts is! num || ev is! String) continue;
        String? s(String k) => j[k] is String ? j[k]! as String : null;
        audit.add(
          AgentAuditEntry(
            time: DateTime.fromMillisecondsSinceEpoch(ts.toInt()),
            event: ev,
            tool: s('tool'),
            profile: s('profile'),
            client: s('client'),
            outcome: s('outcome'),
            approver: s('approver'),
          ),
        );
      } on FormatException {
        continue;
      }
    }
  }
  return AgentCliSnapshot(
    profiles: profiles,
    tokens: tokens,
    audit: audit,
    trusts: trusts,
  );
}

List<AgentTrustInfo> _readTrusts(File agents, {DateTime? now}) {
  final out = <AgentTrustInfo>[];
  if (!agents.existsSync()) return out;
  final t = now ?? DateTime.now();
  try {
    final j = jsonDecode(agents.readAsStringSync());
    final meta = j is Map<String, Object?> ? j['meta'] : null;
    final trusts = meta is Map<String, Object?> ? meta['trusts'] : null;
    if (trusts is! Map<String, Object?>) return out;
    for (final e in trusts.entries) {
      final v = e.value;
      if (v is! Map<String, Object?> || v['until'] is! int) continue;
      final until = DateTime.fromMillisecondsSinceEpoch(v['until']! as int);
      if (!t.isBefore(until)) continue;
      out.add(
        AgentTrustInfo(
          profile: sanitizeAgentText(e.key, 60) ?? '?',
          until: until,
          by: sanitizeAgentText(v['by'], 60) ?? '',
        ),
      );
    }
  } on FormatException {
    // unreadable: show nothing
  }
  out.sort((a, b) => a.until.compareTo(b.until));
  return out;
}

/// Revokes "Trust this agent" for [profile] by deleting its record from the CLI's
/// `agents.json` (no key needed: deleting only takes trust away). The CLI re-reads the file on
/// every request, so running agents ask again at once. Returns whether a record was removed.
bool revokeCliAgentTrust(String configDir, String profile) {
  final f = File(_join(configDir, 'agents.json'));
  if (!f.existsSync()) return false;
  final Object? j;
  try {
    j = jsonDecode(f.readAsStringSync());
  } on FormatException {
    return false;
  }
  if (j is! Map<String, Object?>) return false;
  final meta = j['meta'];
  final trusts = meta is Map<String, Object?> ? meta['trusts'] : null;
  if (trusts is! Map<String, Object?> || !trusts.containsKey(profile)) {
    return false;
  }
  trusts.remove(profile);
  // In place, so the file keeps its owner-only mode.
  f.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(j),
    flush: true,
  );
  return true;
}

/// One AI app detected on this desktop machine for Quick Connect.
class DetectedAiClient {
  const DetectedAiClient({
    required this.id,
    required this.label,
    required this.configPath,
    required this.installed,
    required this.connected,
  });

  final String id;
  final String label;
  final String configPath;
  final bool installed;
  final bool connected;
}

/// Detects supported AI apps (`claude-code`, `claude-desktop`, `cursor`, `codex`, `vscode`,
/// `windsurf`) and checks whether `liso` is already configured in each one.
/// Sandbox-safe: any unreadable directory is skipped rather than throwing.
List<DetectedAiClient> detectDesktopAiClients([
  Map<String, String>? env,
  bool? windows,
  bool? macOS,
]) {
  final e = env ?? Platform.environment;
  final win = windows ?? Platform.isWindows;
  final mac = macOS ?? (!win && Platform.isMacOS);
  final home = win
      ? e['USERPROFILE'] ?? e['HOME'] ?? ''
      : e['HOME'] ?? e['USERPROFILE'] ?? '';
  if (home.isEmpty) return const [];
  final appData = e['APPDATA'] ?? _join(home, 'AppData', 'Roaming');
  final xdg = e['XDG_CONFIG_HOME'] ?? _join(home, '.config');

  String cfgFor(String id) => switch (id) {
    'claude-code' => _join(home, '.claude.json'),
    'claude-desktop' =>
      mac
          ? _join(
              _join(home, 'Library', 'Application Support', 'Claude'),
              'claude_desktop_config.json',
            )
          : win
          ? _join(appData, 'Claude', 'claude_desktop_config.json')
          : _join(xdg, 'Claude', 'claude_desktop_config.json'),
    'cursor' => _join(home, '.cursor', 'mcp.json'),
    'codex' => _join(e['CODEX_HOME'] ?? _join(home, '.codex'), 'config.toml'),
    'vscode' =>
      mac
          ? _join(
              _join(home, 'Library', 'Application Support', 'Code'),
              'User',
              'mcp.json',
            )
          : win
          ? _join(appData, 'Code', 'User', 'mcp.json')
          : _join(xdg, 'Code', 'User', 'mcp.json'),
    'windsurf' => _join(home, '.codeium', 'windsurf', 'mcp_config.json'),
    _ => '',
  };

  const specs = <(String, String)>[
    ('claude-code', 'Claude Code'),
    ('claude-desktop', 'Claude Desktop'),
    ('cursor', 'Cursor'),
    ('codex', 'Codex'),
    ('vscode', 'VS Code'),
    ('windsurf', 'Windsurf'),
  ];

  final out = <DetectedAiClient>[];
  for (final (id, label) in specs) {
    final cfgPath = cfgFor(id);
    if (cfgPath.isEmpty) continue;
    var installed = false;
    var connected = false;
    try {
      final f = File(cfgPath);
      final fileExists = f.existsSync();
      final parentDir = id == 'claude-code'
          ? Directory(_join(home, '.claude'))
          : f.parent;
      installed = fileExists || parentDir.existsSync();
      if (fileExists) {
        final raw = f.readAsStringSync();
        connected = id == 'codex'
            ? raw.contains('[mcp_servers.liso]')
            : raw.contains('"liso"');
      }
    } on Object {
      // Sandbox or permission denied: skip cleanly.
      continue;
    }
    if (installed) {
      out.add(
        DetectedAiClient(
          id: id,
          label: label,
          configPath: cfgPath,
          installed: installed,
          connected: connected,
        ),
      );
    }
  }
  return out;
}
