// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:path/path.dart' as p;

import '../output.dart' show sanitizeText;
import '../windows.dart';

/// What an MCP client asks to do.
enum ApprovalAction {
  read('read'),
  write('change'),
  create('create'),

  /// Trash, permanent delete, folder delete, member removal.
  delete('delete'),

  /// Invite members or change their roles.
  share('share'),

  /// Run a command with secrets from the vault in its environment.
  exec('run a command with'),

  /// Send data derived from a secret to an outside service (breach check).
  external('check online');

  const ApprovalAction(this.verb);
  final String verb;

  /// Whether a time-limited grant (`--approve-for`, the desktop app's "Allow for 15 min") may
  /// cover later requests of this kind.
  bool get grantable => this == read || this == write;
}

/// One approval request. Titles and reasons are untrusted (they may contain prompt-injection
/// text); approvers show them quoted and never act on them.
class ApprovalRequest {
  ApprovalRequest({
    required this.action,
    required this.tool,
    required this.profile,
    this.clientName,
    this.clientVersion,
    this.itemId,
    this.itemTitle,
    this.vaultId,
    this.vaultName,
    this.folder,
    this.field,
    this.reason,
    this.detail,
  });

  final ApprovalAction action;
  final String tool;
  final String profile;
  final String? clientName;
  final String? clientVersion;
  final String? itemId;
  final String? itemTitle;
  final String? vaultId;
  final String? vaultName;
  final String? folder;
  final String? field;

  /// Free text from the agent (unverified).
  final String? reason;

  /// What exactly happens, written by Liso (command line, member, number of items...). May quote
  /// untrusted text; shown sanitized.
  final String? detail;

  /// Text shown in dialogs.
  String get message {
    final client = sanitizeText(clientName ?? 'an MCP client', max: 60);
    final b = StringBuffer()
      ..writeln('$client (Liso profile "${sanitizeText(profile, max: 40)}") wants to '
          '${action.verb.toUpperCase()} ${field == null ? 'an item' : 'the field "${sanitizeText(field!, max: 60)}" of'}:')
      ..writeln()
      ..writeln('  "${sanitizeText(itemTitle ?? '(new item)', max: 120)}"')
      ..writeln('  vault: ${sanitizeText(vaultName ?? vaultId ?? '-', max: 60)}')
      ..writeln('  tool: ${sanitizeText(tool, max: 40)}');
    if (detail != null && detail!.trim().isNotEmpty) {
      b.writeln('  ${sanitizeText(detail!, max: 300)}');
    }
    if (reason != null && reason!.trim().isNotEmpty) {
      b
        ..writeln()
        ..writeln('Reason given by the agent (unverified): ${sanitizeText(reason!, max: 200)}');
    }
    b
      ..writeln()
      ..write('Allow it once?');
    return b.toString();
  }

  /// Key for `--approve-for` grants.
  String get grantKey => '${action.name}|${itemId ?? '*new*'}|${field ?? '*'}';

  Map<String, Object?> toIpcJson(String requestId, String nonce, Duration timeout) => {
    'v': 1,
    'type': 'liso.approval.request',
    'request_id': requestId,
    'nonce': nonce,
    'action': action.name,
    'tool': tool,
    'profile': profile,
    'client': {'name': clientName, 'version': clientVersion},
    'item': {'id': itemId, 'title': itemTitle, 'vault_id': vaultId, 'vault': vaultName, 'folder': folder},
    'field': field,
    'reason': reason,
    'detail': detail,
    'requested_at': DateTime.now().millisecondsSinceEpoch,
    'timeout_ms': timeout.inMilliseconds,
  };
}

class ApprovalDecision {
  const ApprovalDecision({required this.approved, required this.approver, this.grant, this.note});

  const ApprovalDecision.denied(this.approver, [this.note])
    : approved = false,
      grant = null;

  final bool approved;

  /// Which approver decided (`desktop-app`, `native-dialog`, `elicitation`, `grant`, `none`).
  final String approver;

  /// How long the user allowed similar requests without asking (desktop app only).
  final Duration? grant;
  final String? note;
}

/// The approver cannot be used right now (not running, no GUI, broken); the chain moves on.
class ApproverUnavailable implements Exception {
  const ApproverUnavailable(this.reason);
  final String reason;
  @override
  String toString() => 'ApproverUnavailable: $reason';
}

abstract interface class Approver {
  String get id;
  Future<bool> isAvailable();

  /// Throws [ApproverUnavailable] to let the next approver decide.
  Future<ApprovalDecision> request(ApprovalRequest r);
}

/// PLAN §9.3 order: desktop app over local IPC, native OS dialog, MCP elicitation; deny when
/// none is available. The first available approver decides; a denial is final.
class ApprovalChain {
  ApprovalChain(this.approvers, {this.approveFor, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final List<Approver> approvers;

  /// `--approve-for`: after an approval, the same action on the same item and field is allowed
  /// without asking until it expires. Only reads and changes are granted this way.
  final Duration? approveFor;

  /// Longest grant the desktop app may give ("Allow for 15 min") when `--approve-for` is not set.
  static const Duration appGrantLimit = Duration(minutes: 15);
  final DateTime Function() _now;
  final Map<String, DateTime> _grants = {};

  Future<ApprovalDecision> approve(ApprovalRequest r) async {
    final g = _grants[r.grantKey];
    if (g != null && r.action.grantable) {
      if (_now().isBefore(g)) {
        return const ApprovalDecision(approved: true, approver: 'grant');
      }
      _grants.remove(r.grantKey);
    }
    for (final a in approvers) {
      bool available;
      try {
        available = await a.isAvailable();
      } on Object {
        available = false;
      }
      if (!available) continue;
      ApprovalDecision d;
      try {
        d = await a.request(r);
      } on ApproverUnavailable {
        continue;
      } on Object {
        return ApprovalDecision.denied(a.id, 'approver failed');
      }
      final limit = approveFor;
      if (d.approved && r.action.grantable) {
        Duration? grant;
        if (limit != null && limit > Duration.zero) {
          grant = d.grant == null || d.grant! > limit ? limit : d.grant!;
        } else if (d.grant != null && d.grant! > Duration.zero) {
          grant = d.grant! > appGrantLimit ? appGrantLimit : d.grant!;
        }
        if (grant != null) _grants[r.grantKey] = _now().add(grant);
      }
      return d;
    }
    return const ApprovalDecision.denied('none', 'no approver available (deny by default)');
  }
}

// ---------------------------------------------------------------- desktop app IPC

/// Size of the desktop-app pairing key (`liso mcp link-app`).
const int approvalKeyLength = 32;

/// Reads the pairing key file: base64url of 32 bytes on the first line. Null when it is
/// missing, malformed, or readable by others: group or other permission bits on POSIX; on
/// Windows an owner other than this user or a DACL entry for anyone besides this user,
/// LocalSystem and Administrators (then IPC approvals are unavailable). [trusted] replaces the
/// Windows check in tests.
Uint8List? loadApprovalKey(String path, {bool Function(String path)? trusted}) {
  try {
    final f = File(path);
    if (!f.existsSync()) return null;
    if (Platform.isWindows) {
      if (!(trusted ?? windowsPathTrusted)(path)) return null;
    } else if (f.statSync().mode & 0x3f != 0) {
      return null; // 0o077
    }
    final k = cr.fromBase64Url(f.readAsLinesSync().first.trim());
    return k.length == approvalKeyLength ? k : null;
  } on Object {
    return null;
  }
}

/// The user id of this process (POSIX `getuid`), or null when it cannot be read.
int? currentUid() {
  if (Platform.isWindows) return null;
  try {
    final getuid = ffi.DynamicLibrary.process().lookupFunction<ffi.Uint32 Function(), int Function()>('getuid');
    return getuid();
  } on Object {
    return null;
  }
}

/// Owner uid of [path] without following links (`stat -f %u` on macOS/BSD, `stat -c %u` on
/// Linux), or null when it cannot be read.
int? fileOwnerUid(String path) {
  if (Platform.isWindows) return null;
  final exe = ['/usr/bin/stat', '/bin/stat'].firstWhere((e) => File(e).existsSync(), orElse: () => '');
  if (exe.isEmpty) return null;
  try {
    final r = Process.runSync(exe, Platform.isLinux ? ['-c', '%u', path] : ['-f', '%u', path]);
    if (r.exitCode != 0) return null;
    return int.tryParse('${r.stdout}'.trim());
  } on Object {
    return null;
  }
}

/// The text the desktop app MACs in its answer (HMAC-SHA256 under the pairing key).
Uint8List approvalResponseMacInput(String requestId, String nonce, String decision, int grantSeconds) =>
    cr.utf8Bytes('liso.approval.response.v1\n$requestId\n$nonce\n$decision\n$grantSeconds');

/// The text the CLI MACs in its request, so the app can ignore requests from other processes.
Uint8List approvalRequestMacInput(String requestId, String nonce, String action, String? itemId, String? field) =>
    cr.utf8Bytes('liso.approval.request.v1\n$requestId\n$nonce\n$action\n${itemId ?? ''}\n${field ?? ''}');

/// The text the app MACs to prove it holds the pairing key before the CLI sends a request over
/// the loopback transport (Windows). Its prefix differs from the request and response inputs,
/// so a hello MAC can never stand in for either.
Uint8List approvalHelloMacInput(String challenge) => cr.utf8Bytes('liso.approval.hello.v1\n$challenge');

/// One connection to the desktop app: lines out, lines in.
abstract interface class ApprovalChannel {
  Future<void> send(String line);

  /// The next line; throws [TimeoutException] after [timeout] and [StateError] when the app
  /// closed the connection.
  Future<String> receive(Duration timeout);
  void close();
}

/// How the CLI reaches the desktop app. [UnixSocketApprovalTransport] on macOS and Linux,
/// [LoopbackApprovalTransport] on Windows; tests can supply their own.
abstract interface class ApprovalTransport {
  /// The socket or endpoint-file path (shown by `liso mcp doctor`).
  String get endpoint;

  /// Owner and permission checks on the endpoint; false makes the approver unavailable.
  bool trusted();

  /// Connects (and authenticates the app where the transport needs it). Throws
  /// [ApproverUnavailable] when the app is not there.
  Future<ApprovalChannel> open(Uint8List key);
}

/// [ApprovalChannel] over a [Socket].
class SocketApprovalChannel implements ApprovalChannel {
  SocketApprovalChannel(this._socket)
    : _lines = StreamIterator(
        _socket.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()),
      );

  final Socket _socket;
  final StreamIterator<String> _lines;

  @override
  Future<void> send(String line) async {
    _socket.write('$line\n');
    await _socket.flush();
  }

  @override
  Future<String> receive(Duration timeout) async {
    if (!await _lines.moveNext().timeout(timeout)) throw StateError('connection closed');
    return _lines.current;
  }

  @override
  void close() => _socket.destroy();
}

/// Unix domain socket transport (macOS, Linux). Before connecting, the socket and its directory
/// must be owned by this user (uid) and have no group or other permission bits.
class UnixSocketApprovalTransport implements ApprovalTransport {
  UnixSocketApprovalTransport(this.socketPath, {int? Function()? uid, int? Function(String path)? ownerOf})
    : _uid = uid ?? currentUid,
      _ownerOf = ownerOf ?? fileOwnerUid;

  final String socketPath;
  final int? Function() _uid;
  final int? Function(String path) _ownerOf;

  @override
  String get endpoint => socketPath;

  @override
  bool trusted() {
    if (Platform.isWindows) return false;
    if (FileSystemEntity.typeSync(socketPath, followLinks: false) != FileSystemEntityType.unixDomainSock) {
      return false;
    }
    final me = _uid();
    if (me == null) return false;
    final dir = p.dirname(socketPath);
    if (FileSystemEntity.typeSync(dir, followLinks: false) != FileSystemEntityType.directory) return false;
    for (final path in [dir, socketPath]) {
      if (FileStat.statSync(path).mode & 0x3f != 0) return false; // no group/other bits (0o077)
      if (_ownerOf(path) != me) return false;
    }
    return true;
  }

  @override
  Future<ApprovalChannel> open(Uint8List key) async {
    try {
      final s = await Socket.connect(InternetAddress(socketPath, type: InternetAddressType.unix), 0)
          .timeout(const Duration(seconds: 2));
      return SocketApprovalChannel(s);
    } on Object {
      throw const ApproverUnavailable('desktop app not listening');
    }
  }
}

/// Loopback TCP transport (Windows, where dart:io has no Unix domain sockets). The app listens
/// on 127.0.0.1 at a random port and writes `{"v":1,"port":N}` to an endpoint file that only
/// this user can read or write. Other local users can reach the port but not the key, so:
///
/// - the endpoint file and its directory must be owned by this user and private
///   ([windowsPathTrusted]; [trustPath] replaces that check, which defaults to the POSIX
///   owner/mode check off Windows);
/// - after connecting, the CLI sends `{"v":1,"type":"liso.approval.hello","challenge"}` and the
///   app must answer `{"v":1,"type":"liso.approval.hello","mac"}` with
///   mac = base64url(HMAC-SHA256(key, [approvalHelloMacInput])) before the request (which
///   carries item titles and the agent's reason) is sent. A process that grabbed a stale port
///   learns nothing and cannot answer;
/// - the request and response that follow are the same MACed lines as on the Unix socket.
class LoopbackApprovalTransport implements ApprovalTransport {
  LoopbackApprovalTransport(this.endpointFile, {bool Function(String path)? trustPath, this.helloTimeout = const Duration(seconds: 5)})
    : _trust = trustPath ?? (Platform.isWindows ? windowsPathTrusted : _posixPrivate);

  final String endpointFile;
  final Duration helloTimeout;
  final bool Function(String path) _trust;

  static bool _posixPrivate(String path) {
    final me = currentUid();
    return me != null && FileStat.statSync(path).mode & 0x3f == 0 && fileOwnerUid(path) == me;
  }

  @override
  String get endpoint => endpointFile;

  @override
  bool trusted() {
    if (FileSystemEntity.typeSync(endpointFile, followLinks: false) != FileSystemEntityType.file) return false;
    final dir = p.dirname(endpointFile);
    if (FileSystemEntity.typeSync(dir, followLinks: false) != FileSystemEntityType.directory) return false;
    return _trust(dir) && _trust(endpointFile);
  }

  /// The port in the endpoint file, or null.
  int? port() {
    try {
      final j = jsonDecode(File(endpointFile).readAsStringSync());
      if (j is! Map<String, Object?> || j['v'] != 1) return null;
      final port = j['port'];
      return port is int && port > 0 && port < 65536 ? port : null;
    } on Object {
      return null;
    }
  }

  @override
  Future<ApprovalChannel> open(Uint8List key) async {
    final port = this.port();
    if (port == null) throw const ApproverUnavailable('no desktop app endpoint');
    Socket s;
    try {
      s = await Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(seconds: 2));
    } on Object {
      throw const ApproverUnavailable('desktop app not listening');
    }
    final ch = SocketApprovalChannel(s);
    try {
      final challenge = cr.toBase64Url(cr.randomBytes(32));
      await ch.send(jsonEncode({'v': 1, 'type': 'liso.approval.hello', 'challenge': challenge}));
      final j = jsonDecode(await ch.receive(helloTimeout));
      final mac = j is Map<String, Object?> && j['v'] == 1 && j['type'] == 'liso.approval.hello' ? j['mac'] : null;
      if (mac is! String ||
          !cr.bytesEqual(cr.fromBase64Url(mac), cr.hmacSha256(key, approvalHelloMacInput(challenge)))) {
        throw const FormatException('bad hello');
      }
      return ch;
    } on Object {
      ch.close();
      throw const ApproverUnavailable('the process on the approval port does not hold the pairing key');
    }
  }
}

/// Approval by the Liso desktop app over local IPC (PLAN §9.3 step 1):
///
/// - Pairing: `liso mcp link-app` writes a random 32-byte key (base64url) to
///   [CliPaths.approvalKey] (0600; on Windows private to the user by ACL). The app reads it once
///   (or the user pastes it) and keeps it in its keychain. Without a key this approver is
///   unavailable.
/// - Transport ([ApprovalTransport]): a Unix domain socket at [defaultSocketPath] on macOS and
///   Linux ([UnixSocketApprovalTransport]); loopback TCP found through a private endpoint file,
///   with a key-proof hello first, on Windows ([LoopbackApprovalTransport]).
/// - One request per connection, UTF-8 JSON terminated by `\n`:
///   `{"v":1,"type":"liso.approval.request","request_id","nonce",
///   "action":"read|write|create|delete|share|exec|external",
///   "tool","profile","client":{"name","version"},"item":{"id","title","vault_id","vault",
///   "folder"},"field","reason","detail","requested_at","timeout_ms","mac"}`, where `mac` is
///   base64url(HMAC-SHA256(key, [approvalRequestMacInput])).
/// - The app shows the request, confirms with biometrics, and answers one line:
///   `{"v":1,"type":"liso.approval.response","request_id","nonce","decision":"approve|deny",
///   "grant_seconds":0,"mac"}` with `mac` = base64url(HMAC-SHA256(key,
///   [approvalResponseMacInput])). `request_id` and `nonce` must echo the request.
/// - No endpoint, wrong owner or permissions, connection refused or a failed hello:
///   unavailable (next approver). Connected but no answer within the timeout, a malformed
///   answer, a mismatched id/nonce or a bad MAC: denied.
class DesktopIpcApprover implements Approver {
  DesktopIpcApprover({
    String? socketPath,
    ApprovalTransport? transport,
    required Uint8List? pairingKey,
    this.timeout = const Duration(seconds: 120),
    int? Function()? uid,
    int? Function(String path)? ownerOf,
  }) : assert(socketPath != null || transport != null),
       transport = transport ??
           (Platform.isWindows
               ? LoopbackApprovalTransport(socketPath!)
               : UnixSocketApprovalTransport(socketPath!, uid: uid, ownerOf: ownerOf)),
       _key = pairingKey == null ? null : Uint8List.fromList(pairingKey);

  final ApprovalTransport transport;
  final Duration timeout;
  final Uint8List? _key;

  /// The socket or endpoint-file path.
  String get socketPath => transport.endpoint;

  /// Longest grant the app may give in one answer.
  static const int maxGrantSeconds = 8 * 3600;

  @override
  String get id => 'desktop-app';

  /// `$LISO_APPROVAL_SOCKET`, else `$XDG_RUNTIME_DIR/liso/approval.sock` on Linux, else
  /// `<run dir>/approval.sock`; Windows: `<run dir>\approval-endpoint.json` (the loopback
  /// endpoint file; [runDir] is [CliPaths.approvalRunDir]). The same owner and permission checks
  /// apply to an overridden path.
  static String defaultSocketPath(String runDir, Map<String, String> env, {bool? windows}) {
    final o = env['LISO_APPROVAL_SOCKET'];
    if (o != null && o.isNotEmpty) return o;
    if (windows ?? Platform.isWindows) return p.windows.join(runDir, 'approval-endpoint.json');
    final xdg = env['XDG_RUNTIME_DIR'];
    if (Platform.isLinux && xdg != null && xdg.isNotEmpty) return p.join(xdg, 'liso', 'approval.sock');
    return p.join(runDir, 'approval.sock');
  }

  /// Owner and permission checks on the endpoint and its directory.
  bool socketTrusted() => transport.trusted();

  @override
  Future<bool> isAvailable() async => _key != null && transport.trusted();

  @override
  Future<ApprovalDecision> request(ApprovalRequest r) async {
    final key = _key;
    if (key == null) throw const ApproverUnavailable('desktop app not linked');
    final requestId = cr.toBase64Url(cr.randomBytes(16));
    final nonce = cr.toBase64Url(cr.randomBytes(16));
    if (!transport.trusted()) throw const ApproverUnavailable('approval endpoint not trusted');
    ApprovalChannel ch;
    try {
      ch = await transport.open(key);
    } on ApproverUnavailable {
      rethrow;
    } on Object {
      throw const ApproverUnavailable('desktop app not listening');
    }
    try {
      final body = r.toIpcJson(requestId, nonce, timeout)
        ..['mac'] = cr.toBase64Url(cr.hmacSha256(
          key,
          approvalRequestMacInput(requestId, nonce, r.action.name, r.itemId, r.field),
        ));
      await ch.send(jsonEncode(body));
      final line = await ch.receive(timeout);
      final j = jsonDecode(line);
      if (j is! Map<String, Object?> ||
          j['v'] != 1 ||
          j['type'] != 'liso.approval.response' ||
          j['request_id'] != requestId ||
          j['nonce'] != nonce) {
        return ApprovalDecision.denied(id, 'invalid answer from the desktop app');
      }
      final decision = j['decision'];
      final secs = j['grant_seconds'] ?? 0;
      final mac = j['mac'];
      if ((decision != 'approve' && decision != 'deny') ||
          secs is! int ||
          secs < 0 ||
          secs > maxGrantSeconds ||
          mac is! String) {
        return ApprovalDecision.denied(id, 'invalid answer from the desktop app');
      }
      Uint8List got;
      try {
        got = cr.fromBase64Url(mac);
      } on Object {
        return ApprovalDecision.denied(id, 'unauthenticated answer from the desktop app');
      }
      final want = cr.hmacSha256(key, approvalResponseMacInput(requestId, nonce, decision as String, secs));
      if (!cr.bytesEqual(got, want)) {
        return ApprovalDecision.denied(id, 'unauthenticated answer from the desktop app');
      }
      final ok = decision == 'approve';
      return ApprovalDecision(
        approved: ok,
        approver: id,
        grant: ok && secs > 0 ? Duration(seconds: secs) : null,
      );
    } on TimeoutException {
      return ApprovalDecision.denied(id, 'no answer from the desktop app');
    } on Object {
      return ApprovalDecision.denied(id, 'desktop app error');
    } finally {
      ch.close();
    }
  }
}

// ---------------------------------------------------------------- native dialog

typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
});

Future<ProcessResult> _run(String exe, List<String> args, {Map<String, String>? environment}) =>
    Process.run(exe, args, environment: environment);

/// Shows a Yes/No dialog with [text] and returns the button id (see [windowsMessageBox]).
typedef WindowsDialog = Future<int> Function(String text, String caption, int timeoutMs);

Future<int> _isolateWindowsDialog(String text, String caption, int timeoutMs) =>
    // MessageBoxTimeoutW blocks its thread: keep the MCP server's isolate responsive
    Isolate.run(() => windowsMessageBox(text, caption, timeoutMs));

/// A native OS dialog (PLAN §9.3 step 2): macOS `osascript`, Linux `zenity` or `kdialog`,
/// Windows a `MessageBoxTimeoutW` box through FFI (no PowerShell). The message goes in as an
/// argument or a native string, never spliced into script text, so a crafted item title cannot
/// change the dialog's code. Every dialog defaults to Deny and gives up (denies) after
/// [timeoutSeconds]. Set `LISO_APPROVAL_NATIVE=0` to turn it off (headless machines, CI).
class NativeDialogApprover implements Approver {
  NativeDialogApprover({
    required this.env,
    ProcessRunner? run,
    WindowsDialog? windowsDialog,
    this.timeoutSeconds = 60,
    String? os,
  }) : _runner = run ?? _run,
       _windowsDialog = windowsDialog ?? _isolateWindowsDialog,
       _os = os ?? Platform.operatingSystem;

  final Map<String, String> env;
  final ProcessRunner _runner;
  final WindowsDialog _windowsDialog;
  final int timeoutSeconds;
  final String _os;

  @override
  String get id => 'native-dialog';

  String? _linuxTool;

  @override
  Future<bool> isAvailable() async {
    if (env['LISO_APPROVAL_NATIVE'] == '0') return false;
    if (_os == 'macos') return File('/usr/bin/osascript').existsSync();
    if (_os == 'windows') return true;
    if (_os == 'linux') {
      if ((env['DISPLAY'] ?? '').isEmpty && (env['WAYLAND_DISPLAY'] ?? '').isEmpty) return false;
      for (final t in const ['zenity', 'kdialog']) {
        final r = await _runner('which', [t]);
        if (r.exitCode == 0) {
          _linuxTool = t;
          return true;
        }
      }
    }
    return false;
  }

  @override
  Future<ApprovalDecision> request(ApprovalRequest r) async {
    final msg = r.message;
    ProcessResult res;
    if (_os == 'macos') {
      res = await _runner('/usr/bin/osascript', [
        '-e', 'on run argv',
        '-e', 'display dialog (item 1 of argv) with title "Liso" buttons {"Deny", "Allow once"} '
            'default button "Deny" with icon caution giving up after $timeoutSeconds',
        '-e', 'end run',
        msg,
      ]);
      if (res.exitCode != 0) throw const ApproverUnavailable('osascript failed');
      final o = '${res.stdout}';
      final ok = o.contains('button returned:Allow once') && !o.contains('gave up:true');
      return ok ? ApprovalDecision(approved: true, approver: id) : ApprovalDecision.denied(id);
    }
    if (_os == 'windows') {
      final b = await _windowsDialog('$msg\n\n(Yes = allow once, No = deny)', 'Liso', timeoutSeconds * 1000);
      if (b == messageBoxYes) return ApprovalDecision(approved: true, approver: id);
      if (b == messageBoxNo) return ApprovalDecision.denied(id);
      if (b == messageBoxTimedOut) return ApprovalDecision.denied(id, 'no answer');
      throw const ApproverUnavailable('no Windows dialog could be shown');
    }
    final tool = _linuxTool ?? 'zenity';
    if (tool == 'zenity') {
      res = await _runner('zenity', [
        '--question', '--no-markup', '--title=Liso', '--text=$msg',
        '--ok-label=Allow once', '--cancel-label=Deny', '--default-cancel',
        '--timeout=$timeoutSeconds',
      ]);
      if (res.exitCode == 0) return ApprovalDecision(approved: true, approver: id);
      if (res.exitCode == 1 || res.exitCode == 5) return ApprovalDecision.denied(id);
      throw const ApproverUnavailable('zenity failed');
    }
    res = await _runner('kdialog', ['--title', 'Liso', '--yes-label', 'Allow once', '--no-label', 'Deny', '--yesno', msg]);
    if (res.exitCode == 0) return ApprovalDecision(approved: true, approver: id);
    if (res.exitCode == 1) return ApprovalDecision.denied(id);
    throw const ApproverUnavailable('kdialog failed');
  }
}

// ---------------------------------------------------------------- MCP elicitation

/// Sends a server-to-client request and returns its `result`, or throws.
typedef ClientRequester = Future<Object?> Function(String method, Map<String, Object?> params, Duration timeout);

/// MCP elicitation (PLAN §9.3 step 3), only when the client advertised the `elicitation`
/// capability. The MCP client is expected to show the form to the user; it is the weakest
/// approver (a compromised or headless client could answer itself), so it comes last and is
/// off unless the profile opts in (`liso mcp profile add --elicitation`).
class ElicitationApprover implements Approver {
  ElicitationApprover({
    required this.clientSupportsElicitation,
    required this.send,
    this.timeout = const Duration(seconds: 120),
  });

  final bool Function() clientSupportsElicitation;
  final ClientRequester send;
  final Duration timeout;

  @override
  String get id => 'elicitation';

  @override
  Future<bool> isAvailable() async => clientSupportsElicitation();

  @override
  Future<ApprovalDecision> request(ApprovalRequest r) async {
    Object? res;
    try {
      res = await send('elicitation/create', {
        'mode': 'form',
        'message': 'Liso approval request\n\n${r.message}',
        'requestedSchema': {
          'type': 'object',
          'properties': {
            'approve': {
              'type': 'boolean',
              'title': 'Allow once',
              'description': 'Allow this single request',
              'default': false,
            },
          },
          'required': ['approve'],
        },
      }, timeout);
    } on TimeoutException {
      return ApprovalDecision.denied(id, 'no answer');
    } on Object {
      return ApprovalDecision.denied(id, 'elicitation failed');
    }
    if (res is Map<String, Object?> && res['action'] == 'accept') {
      final c = res['content'];
      if (c is Map<String, Object?> && c['approve'] == true) {
        return ApprovalDecision(approved: true, approver: id);
      }
    }
    return ApprovalDecision.denied(id);
  }
}
