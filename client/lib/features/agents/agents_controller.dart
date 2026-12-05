// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';

import '../../core/secure_platform.dart';
import '../../state/providers.dart';
import 'agent_bridge.dart';
import 'approval_queue.dart';

/// The AI Agents page exists in the desktop apps only (the CLI runs there).
bool get agentsPageAvailable =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.windows);

/// Approvals from the CLI: a Unix socket on macOS and Linux, loopback TCP behind a private
/// endpoint file and a key-proof hello on Windows (agent_bridge.dart).
bool get agentApprovalsSupported => agentsPageAvailable;

class AgentsState {
  const AgentsState({
    this.configDir,
    this.socketPath,
    this.linked = false,
    this.listening = false,
    this.folderBlocked = false,
    this.error,
    this.snapshot,
    this.pending = const [],
    this.detectedClients = const [],
  });

  final String? configDir;
  final String? socketPath;

  /// A pairing key is in the keychain.
  final bool linked;
  final bool listening;

  /// The sandbox keeps the app out of the CLI folder until the user picks it.
  final bool folderBlocked;
  final String? error;
  final AgentCliSnapshot? snapshot;
  final List<PendingApproval> pending;
  final List<DetectedAiClient> detectedClients;

  AgentsState copyWith({
    String? configDir,
    String? socketPath,
    bool? linked,
    bool? listening,
    bool? folderBlocked,
    String? Function()? error,
    AgentCliSnapshot? Function()? snapshot,
    List<PendingApproval>? pending,
    List<DetectedAiClient>? detectedClients,
  }) => AgentsState(
    configDir: configDir ?? this.configDir,
    socketPath: socketPath ?? this.socketPath,
    linked: linked ?? this.linked,
    listening: listening ?? this.listening,
    folderBlocked: folderBlocked ?? this.folderBlocked,
    error: error == null ? this.error : error(),
    snapshot: snapshot == null ? this.snapshot : snapshot(),
    pending: pending ?? this.pending,
    detectedClients: detectedClients ?? this.detectedClients,
  );
}

/// What the controller needs from the OS: platform support, the environment (CLI folder and
/// socket path) and the pairing key in the keychain. Tests override it.
class AgentsPlatform {
  const AgentsPlatform();

  static const _keyName = 'liso.agents.approval_key';
  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  bool get supported => agentApprovalsSupported;
  Map<String, String> get environment => Platform.environment;

  /// The stored pairing key (base64url), or null.
  Future<String?> readKey() => _storage.read(key: _keyName);
  Future<void> writeKey(String value) =>
      _storage.write(key: _keyName, value: value);
  Future<void> deleteKey() => _storage.delete(key: _keyName);

  static const _unlinkedName = 'liso.agents.unlinked';
  static const MethodChannel _folders = MethodChannel(
    'com.liso.app/folder_access',
  );

  /// Whether the user unlinked on purpose (then the app does not link itself again from the
  /// CLI's key file until the user clicks Link).
  Future<bool> userUnlinked() async {
    try {
      return await _storage.read(key: _unlinkedName) == '1';
    } on Object {
      return false;
    }
  }

  Future<void> setUserUnlinked(bool value) async {
    try {
      if (value) {
        await _storage.write(key: _unlinkedName, value: '1');
      } else {
        await _storage.delete(key: _unlinkedName);
      }
    } on Object {
      // keychain unavailable: auto-link stays on
    }
  }

  /// macOS (sandboxed): the CLI folder the user picked in an earlier session, from its saved
  /// security-scoped bookmark, with access started again. Null elsewhere or when none is saved.
  Future<String?> restoreFolder() async {
    if (!Platform.isMacOS) return null;
    try {
      return await _folders.invokeMethod<String>('restore');
    } on Object {
      return null;
    }
  }

  /// Lets the user pick the CLI folder. On macOS the native panel also saves a
  /// security-scoped bookmark, so access survives restarts.
  Future<String?> pickFolder(String? initial) async {
    if (Platform.isMacOS) {
      try {
        return await _folders.invokeMethod<String>('pick', {
          'initial': initial,
        });
      } on MissingPluginException {
        // fall through to file_picker (session-only access)
      }
    }
    final uri = await FilePicker.pickDirectory(initialDirectory: initial);
    if (uri == null || uri.scheme != 'file') return null;
    return uri.toFilePath();
  }

  /// macOS: forgets the saved folder bookmark.
  Future<void> forgetFolder() async {
    if (!Platform.isMacOS) return;
    try {
      await _folders.invokeMethod<void>('forget');
    } on Object {
      // nothing saved
    }
  }
}

final agentsPlatformProvider = Provider<AgentsPlatform>(
  (_) => const AgentsPlatform(),
);

/// Runs the approval socket (Windows: loopback endpoint) while an account is on this device
/// and the CLI is linked, locked or not: the pairing key is in the keychain, not the vault,
/// and approving asks for re-authentication. Requests feed [agentApprovalQueueProvider].
/// Locking and unlocking do not restart the server, so pending requests survive a lock.
final agentsProvider = NotifierProvider<AgentsController, AgentsState>(
  AgentsController.new,
);

/// Requests waiting for the user from every source (the sidebar shows the count).
final pendingAgentApprovalsProvider = Provider<int>(
  (ref) => ref.watch(agentApprovalQueueProvider.select((q) => q.length)),
);

class AgentsController extends Notifier<AgentsState> {
  ApprovalServer? _server;
  StreamSubscription<List<PendingApproval>>? _sub;

  /// Queue ids of the local requests this controller put in the queue.
  final Set<String> _queued = {};

  AgentsPlatform get _platform => ref.read(agentsPlatformProvider);
  AgentApprovalQueue? _queue;

  /// A folder the user picked this session (sandbox access lasts until the app quits).
  static String? _pickedDir;

  @override
  AgentsState build() {
    // Only "is there an account" matters: lock and unlock must not rebuild (a rebuild stops
    // the server, which denies what is pending).
    final hasAccount = ref.watch(
      lisoStateProvider.select(
        (s) => s == LisoState.locked || s == LisoState.unlocked,
      ),
    );
    final platform = ref.watch(agentsPlatformProvider);
    _queue = ref.read(agentApprovalQueueProvider.notifier);
    ref.onDispose(_stopServer);
    if (!platform.supported || !hasAccount) return const AgentsState();
    final env = platform.environment;
    final dir = _pickedDir ?? cliConfigDir(env);
    final initial = AgentsState(
      configDir: dir,
      socketPath: approvalSocketPath(dir, env),
    );
    unawaited(Future.microtask(_start));
    return initial;
  }

  Future<Uint8List?> _storedKey() async {
    try {
      final v = await _platform.readKey();
      return v == null ? null : parseApprovalKey(v);
    } on Object {
      return null;
    }
  }

  Future<void> _start() async {
    if (_pickedDir == null) {
      final restored = await _platform.restoreFolder();
      if (restored != null) _useFolder(restored);
    }
    final key = await _storedKey() ?? await _autoLinkKey();
    state = state.copyWith(linked: key != null);
    refresh();
    if (key != null) await _listen(key);
  }

  void _useFolder(String dir) {
    _pickedDir = dir;
    state = state.copyWith(
      configDir: dir,
      socketPath: approvalSocketPath(dir, _platform.environment),
    );
  }

  /// Links without a click when `liso mcp connect` (or `link-app`) left a pairing key in the
  /// CLI folder and the user has not unlinked on purpose. Only reads an existing key; it never
  /// creates one (that stays the Link button's job). The key file is owner-only, the same trust
  /// the Link button relies on.
  Future<Uint8List?> _autoLinkKey() async {
    final dir = state.configDir;
    if (dir == null || await _platform.userUnlinked()) return null;
    Uint8List? key;
    try {
      key = readApprovalKeyFile(dir, _platform.environment);
    } on Object {
      return null;
    }
    if (key == null) return null;
    try {
      await _platform.writeKey(cr.toBase64Url(key));
    } on Object {
      // keychain unavailable: linked for this session only
    }
    return key;
  }

  /// Re-reads profiles, tokens, detected AI apps and the audit log.
  void refresh() {
    final detected = detectDesktopAiClients(_platform.environment);
    final dir = state.configDir;
    if (dir == null) {
      state = state.copyWith(detectedClients: detected);
      return;
    }
    try {
      final snap = readCliSnapshot(dir);
      state = state.copyWith(
        folderBlocked: false,
        snapshot: () => snap,
        detectedClients: detected,
      );
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      // ENOENT / ERROR_FILE_NOT_FOUND, or Windows ERROR_PATH_NOT_FOUND: the CLI never ran here
      final missing = code == 2 || (Platform.isWindows && code == 3);
      state = state.copyWith(
        folderBlocked: !missing,
        detectedClients: detected,
        snapshot: () => missing
            ? AgentCliSnapshot(
                profiles: const [],
                tokens: const [],
                audit: const [],
              )
            : null,
      );
    }
  }

  Future<void>? _listening;

  /// Serialized: overlapping calls (a double "Link", or link during restore) would each start
  /// a server and leak the first one.
  Future<void> _listen(Uint8List key) {
    final prev = _listening;
    final next = () async {
      if (prev != null) await prev.catchError((_) {});
      await _startListening(key);
    }();
    return _listening = next;
  }

  Future<void> _startListening(Uint8List key) async {
    await _stopServer();
    final path = state.socketPath;
    if (path == null) return;
    var s = ApprovalServer(socketPath: path, key: key);
    try {
      try {
        await s.start();
      } on Object catch (e) {
        // The Mac sandbox never lets the app bind a Unix socket outside its container, even
        // in the folder the user picked; files there are fine. Listen on loopback and write
        // the endpoint file beside the socket path (the CLI looks there too, and makes the
        // app prove it holds the pairing key first).
        if (Platform.isWindows || !sandboxBlocked(e)) rethrow;
        await s.dispose();
        s = ApprovalServer(
          key: key,
          endpoint: LoopbackApprovalEndpoint(loopbackEndpointPath(path)),
        );
        await s.start();
      }
    } on Object catch (e) {
      await s.dispose();
      state = state.copyWith(
        listening: false,
        error: () => switch (e) {
          FileSystemException(:final osError, :final message) =>
            osError?.message ?? message,
          SocketException(:final osError, :final message) =>
            osError?.message ?? message,
          _ => '$e',
        },
        // keep a block refresh() already found; a bind the sandbox refuses is one too
        folderBlocked: state.folderBlocked || sandboxBlocked(e),
      );
      return;
    }
    _server = s;
    _sub = s.changes.listen(_onPending);
    state = state.copyWith(
      listening: true,
      folderBlocked: false,
      error: () => null,
    );
  }

  /// Mirrors the server's pending list into the shared queue: new requests are added, ones
  /// the server dropped (expired, or the CLI went away) are removed.
  void _onPending(List<PendingApproval> list) {
    state = state.copyWith(pending: list);
    final AgentApprovalQueue queue =
        _queue ?? ref.read(agentApprovalQueueProvider.notifier);
    _queue = queue;
    final ids = <String>{};
    for (final p in list) {
      final id = ApprovalPrompt.localId(p.info.requestId);
      ids.add(id);
      if (_queued.contains(id)) continue;
      final server = _server;
      final prompt = ApprovalPrompt.fromLocal(
        p,
        answer: (decision, grant, _) async {
          if (server == null) return;
          if (decision == ApprovalDecision.approve) {
            await server.approve(p, forAWhile: grant > 0);
          } else {
            await server.deny(p);
          }
        },
        trust: (seconds) async {
          if (server == null) return;
          await server.trust(p, seconds);
          // The CLI writes the trust record when it gets the answer: show it shortly after.
          Timer(const Duration(seconds: 2), () {
            if (ref.mounted) refresh();
          });
        },
      );
      if (queue.add(prompt)) _queued.add(id);
    }
    for (final id in [..._queued]) {
      if (!ids.contains(id)) {
        _queued.remove(id);
        queue.remove(id);
      }
    }
  }

  Future<void> _stopServer() async {
    await _sub?.cancel();
    _sub = null;
    final s = _server;
    _server = null;
    _dropQueued();
    await s?.dispose();
  }

  /// The server is going away (unlink, sign-out, folder change): it denies its requests, so
  /// they leave the queue. Deferred: this also runs from onDispose, where ref is off limits.
  void _dropQueued() {
    if (_queued.isEmpty) return;
    final ids = [..._queued];
    _queued.clear();
    final queue = _queue;
    if (queue == null) return;
    scheduleMicrotask(() {
      try {
        for (final id in ids) {
          queue.remove(id, outcome: ApprovalOutcome.cancelled);
        }
      } on Object {
        // the container was disposed
      }
    });
  }

  /// Links with the key in `approval-link.key` (creating one automatically if the CLI folder is
  /// writable, so the user does not need to run `liso mcp link-app` first) or [pasted].
  /// Returns false when no valid key could be read or created.
  Future<bool> link({String? pasted}) async {
    final dir = state.configDir;
    Uint8List? key;
    if (pasted != null) {
      key = parseApprovalKey(pasted);
    } else if (dir != null) {
      try {
        key = readApprovalKeyFile(dir, _platform.environment);
      } on FileSystemException {
        key = null;
      }
      if (key == null) {
        try {
          await cr.ready();
          final generated = cr.randomBytes(approvalKeyLength);
          writeApprovalKeyFile(dir, generated, _platform.environment);
          key = generated;
        } on Object {
          key = null;
        }
      }
    }
    if (key == null) return false;
    await _platform.writeKey(cr.toBase64Url(key));
    await _platform.setUserUnlinked(false);
    state = state.copyWith(linked: true);
    await _listen(key);
    return true;
  }

  /// Ends "Trust this agent" for [profile] (the CLI asks again from its next request).
  bool revokeTrust(String profile) {
    final dir = state.configDir;
    if (dir == null) return false;
    bool ok;
    try {
      ok = revokeCliAgentTrust(dir, profile);
    } on Object {
      ok = false;
    }
    refresh();
    return ok;
  }

  Future<void> unlink() async {
    await _stopServer();
    await _platform.setUserUnlinked(true);
    try {
      await _platform.deleteKey();
    } on Object {
      // nothing stored
    }
    state = state.copyWith(linked: false, listening: false, pending: const []);
  }

  /// Tries again after a failed start: re-reads the folder and reopens the socket.
  Future<void> retry() async {
    refresh();
    final key = await _storedKey() ?? await _autoLinkKey();
    state = state.copyWith(linked: key != null);
    if (key != null) await _listen(key);
  }

  /// Lets the user pick the CLI folder. On macOS the access is remembered across restarts
  /// (security-scoped bookmark); then the app links itself if the CLI left a pairing key.
  Future<void> chooseFolder() async {
    final picked0 = await BackgroundLockSuppressor.run(
      () => _platform.pickFolder(state.configDir),
    );
    if (picked0 == null) return;
    var picked = picked0;
    while (picked.length > 1 && picked.endsWith(Platform.pathSeparator)) {
      picked = picked.substring(0, picked.length - 1);
    }
    _useFolder(picked);
    refresh();
    final key = await _storedKey() ?? await _autoLinkKey();
    if (key != null) {
      state = state.copyWith(linked: true);
      await _listen(key);
    }
  }

  // No approve() here on purpose: approvals go through the approval sheet, which asks for
  // re-authentication first. Denying needs none.
  Future<void> deny(PendingApproval e) async => ref
      .read(agentApprovalQueueProvider.notifier)
      .answer(ApprovalPrompt.localId(e.info.requestId), ApprovalDecision.deny);
}

/// Whether [e] is the macOS sandbox (or file permissions) keeping the app out of the CLI
/// folder: EPERM or EACCES from opening a file or binding the approval socket there.
bool sandboxBlocked(Object e) {
  final code = switch (e) {
    FileSystemException(:final osError) => osError?.errorCode,
    SocketException(:final osError) => osError?.errorCode,
    _ => null,
  };
  return !Platform.isWindows && (code == 1 || code == 13);
}
