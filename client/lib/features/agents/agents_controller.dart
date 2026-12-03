// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';

import '../../state/providers.dart';
import 'agent_bridge.dart';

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

  AgentsState copyWith({
    String? configDir,
    String? socketPath,
    bool? linked,
    bool? listening,
    bool? folderBlocked,
    String? Function()? error,
    AgentCliSnapshot? Function()? snapshot,
    List<PendingApproval>? pending,
  }) => AgentsState(
    configDir: configDir ?? this.configDir,
    socketPath: socketPath ?? this.socketPath,
    linked: linked ?? this.linked,
    listening: listening ?? this.listening,
    folderBlocked: folderBlocked ?? this.folderBlocked,
    error: error == null ? this.error : error(),
    snapshot: snapshot == null ? this.snapshot : snapshot(),
    pending: pending ?? this.pending,
  );
}

/// Runs the approval socket (Windows: loopback endpoint) while the vault is unlocked and the
/// CLI is linked; a locked app closes it, so the CLI falls through to its next approver (the
/// system dialog).
final agentsProvider = NotifierProvider<AgentsController, AgentsState>(
  AgentsController.new,
);

/// Requests waiting for the user (the sidebar shows the count).
final pendingAgentApprovalsProvider = Provider<int>(
  (ref) => ref.watch(agentsProvider.select((s) => s.pending.length)),
);

class AgentsController extends Notifier<AgentsState> {
  static const _keyName = 'liso.agents.approval_key';
  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  ApprovalServer? _server;
  StreamSubscription<List<PendingApproval>>? _sub;

  /// A folder the user picked this session (sandbox access lasts until the app quits).
  static String? _pickedDir;

  @override
  AgentsState build() {
    final unlocked = ref.watch(lisoStateProvider) == LisoState.unlocked;
    ref.onDispose(_stopServer);
    if (!agentApprovalsSupported || !unlocked) return const AgentsState();
    final env = Platform.environment;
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
      final v = await _storage.read(key: _keyName);
      return v == null ? null : parseApprovalKey(v);
    } on Object {
      return null;
    }
  }

  Future<void> _start() async {
    final key = await _storedKey();
    state = state.copyWith(linked: key != null);
    refresh();
    if (key != null) await _listen(key);
  }

  /// Re-reads profiles, tokens and the audit log.
  void refresh() {
    final dir = state.configDir;
    if (dir == null) return;
    try {
      final snap = readCliSnapshot(dir);
      state = state.copyWith(folderBlocked: false, snapshot: () => snap);
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      // ENOENT / ERROR_FILE_NOT_FOUND, or Windows ERROR_PATH_NOT_FOUND: the CLI never ran here
      final missing = code == 2 || (Platform.isWindows && code == 3);
      state = state.copyWith(
        folderBlocked: !missing,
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

  Future<void> _listen(Uint8List key) async {
    await _stopServer();
    final path = state.socketPath;
    if (path == null) return;
    final s = ApprovalServer(socketPath: path, key: key);
    try {
      await s.start();
    } on Object catch (e) {
      await s.dispose();
      state = state.copyWith(
        listening: false,
        error: () =>
            e is FileSystemException ? (e.osError?.message ?? e.message) : '$e',
        folderBlocked: e is FileSystemException && e.osError?.errorCode == 1,
      );
      return;
    }
    _server = s;
    _sub = s.changes.listen((list) => state = state.copyWith(pending: list));
    state = state.copyWith(listening: true, error: () => null);
  }

  Future<void> _stopServer() async {
    await _sub?.cancel();
    _sub = null;
    final s = _server;
    _server = null;
    await s?.dispose();
  }

  /// Links with the key in `approval-link.key` (if the app can read the folder) or [pasted].
  /// Returns false when no valid key was found.
  Future<bool> link({String? pasted}) async {
    final dir = state.configDir;
    final key = pasted != null
        ? parseApprovalKey(pasted)
        : dir == null
        ? null
        : readApprovalKeyFile(dir);
    if (key == null) return false;
    await _storage.write(key: _keyName, value: cr.toBase64Url(key));
    state = state.copyWith(linked: true);
    await _listen(key);
    return true;
  }

  Future<void> unlink() async {
    await _stopServer();
    try {
      await _storage.delete(key: _keyName);
    } on Object {
      // nothing stored
    }
    state = state.copyWith(linked: false, listening: false, pending: const []);
  }

  /// Lets the user pick the CLI folder (grants the sandboxed app access for this session).
  Future<void> chooseFolder() async {
    final uri = await FilePicker.pickDirectory(
      initialDirectory: state.configDir,
    );
    if (uri == null || uri.scheme != 'file') return;
    var picked = uri.toFilePath();
    while (picked.length > 1 && picked.endsWith(Platform.pathSeparator)) {
      picked = picked.substring(0, picked.length - 1);
    }
    _pickedDir = picked;
    final env = Platform.environment;
    state = state.copyWith(
      configDir: picked,
      socketPath: approvalSocketPath(picked, env),
    );
    refresh();
    final key = await _storedKey();
    if (key != null) await _listen(key);
  }

  Future<void> approve(PendingApproval e, {bool forAWhile = false}) async =>
      _server?.approve(e, forAWhile: forAWhile);

  Future<void> deny(PendingApproval e) async => _server?.deny(e);
}
