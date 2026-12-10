// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';

import 'config.dart';
import 'io.dart';
import 'mcp/approval.dart';
import 'output.dart';
import 'packs/loader.dart';
import 'plan.dart';
import 'session.dart';

/// Test and embedding hooks. Production code leaves everything null.
class CliOverrides {
  const CliOverrides({
    this.kdf,
    this.httpClient,
    this.approvers,
    this.deviceName,
    this.childEnvironment,
    this.mcpInput,
    this.mcpOutput,
    this.now,
    this.serveUntil,
    this.onListening,
    this.entitlements,
    this.approvals,
    this.hostname,
  });

  /// Argon2id cost for new password slots (tests use [LisoKdfConfig.testing]).
  final LisoKdfConfig? kdf;
  final http.Client? httpClient;

  /// Replaces the MCP approval chain (tests never show real dialogs).
  final List<Approver>? approvers;
  final String? deviceName;

  /// Base environment for `liso run` children (default: this process's environment).
  final Map<String, String>? childEnvironment;

  /// stdio for `liso mcp` (default: the process stdin/stdout).
  final Stream<List<int>>? mcpInput;
  final StreamSink<List<int>>? mcpOutput;

  /// Clock for session and agent-token expiry.
  final DateTime Function()? now;

  /// `liso serve` and `liso mcp --http` stop when this completes (default: Ctrl+C / SIGTERM).
  final Future<void>? serveUntil;

  /// Called with the bound port of `liso serve` / `liso mcp --http`.
  final void Function(int port)? onListening;

  /// Replaces `GET /cloud/v1/entitlements` (tests); null answers read as "unknown plan".
  final Future<Map<String, Object?>?> Function()? entitlements;

  /// Replaces `liso.approvals` (remote approvals against a fake relay in tests).
  final AgentApprovalService Function(Liso liso)? approvals;

  /// Replaces `Platform.localHostname` in remote approval requests.
  final String? hostname;
}

/// The approvals API for [liso] (the test override, else `liso.approvals`), or null while it
/// cannot relay requests (locked, local-only or offline).
AgentApprovalService? approvalServiceFor(CliOverrides o, Liso liso) {
  final f = o.approvals;
  if (f != null) return f(liso);
  if (!liso.isUnlocked || liso.isLocalOnly || liso.session == null) return null;
  return liso.approvals;
}

/// This machine's name for approval requests.
String approvalHostname(CliOverrides o) {
  if (o.hostname != null) return o.hostname!;
  try {
    return Platform.localHostname;
  } on Object {
    return 'unknown';
  }
}

PackRegistry? _cachedPacks;
String? _cachedPacksDir;

/// Per-invocation state: global options, config, output, and the opened [Liso].
class CliContext {
  CliContext({
    required this.io,
    required this.configDir,
    this.json = false,
    this.quiet = false,
    this.noInteraction = false,
    this.raw = false,
    this.pretty = false,
    this.sessionArg,
    this.overrides = const CliOverrides(),
  });

  final CliIo io;
  final String configDir;
  final bool json;
  final bool quiet;
  final bool noInteraction;

  /// `--raw`: values only, no descriptive text.
  final bool raw;

  /// `--pretty`: indented JSON.
  final bool pretty;
  final String? sessionArg;
  final CliOverrides overrides;

  late final CliPaths paths = CliPaths(configDir, approvalDir: approvalDirFor(configDir, io.env));
  late CliConfig config = CliConfig.load(paths);
  late final Printer printer = Printer(io, json: json, quiet: quiet, raw: raw, pretty: pretty);

  Liso? _liso;

  /// Liso Cloud plan gating (TOTP codes, Password Health, breach checks).
  late final PlanGate plan = PlanGate(() => _liso, fetch: overrides.entitlements);
  CliKeyStore? _keys;
  final List<String> syncWarnings = [];
  StreamSubscription<SyncEvent>? _syncSub;

  bool get debug => io.env['LISO_DEBUG'] == '1';

  int get nowMs => (overrides.now ?? DateTime.now)().millisecondsSinceEpoch;

  /// Session key text from `--session`, `--session-file`, `--session -` or `LISO_SESSION`.
  String? get sessionText {
    final s = sessionArg ?? io.env['LISO_SESSION'];
    return s == null || s.trim().isEmpty ? null : s;
  }

  /// Whether prompts are allowed.
  bool get canPrompt => !noInteraction;

  /// First-party (embedded) and installed packs.
  PackRegistry get packs {
    if (_cachedPacks != null && _cachedPacksDir == paths.packsDir) return _cachedPacks!;
    final report = PackLoadReport();
    final r = loadPackRegistry(installedDir: paths.packsDir, report: report);
    for (final w in report.warnings) {
      printer.note('warning: pack $w');
    }
    _cachedPacksDir = paths.packsDir;
    return _cachedPacks = r;
  }

  /// Drops the cached registry after `pack install|remove`.
  static void invalidatePacks() => _cachedPacks = null;

  Uri? get serverUrl {
    if (config.localOnly) return null;
    final s = config.server;
    return s == null ? null : Uri.parse(s);
  }

  String get deviceName {
    if (overrides.deviceName != null) return overrides.deviceName!;
    try {
      return 'liso-cli on ${Platform.localHostname}';
    } on Object {
      return 'liso-cli';
    }
  }

  /// Opens the local store (no unlock).
  Future<Liso> open() async {
    final existing = _liso;
    if (existing != null) return existing;
    await cr.ready();
    paths.ensure();
    final keys = _keys = CliKeyStore(paths.deviceKeys, sessionKey: decodeSessionKey(sessionText));
    // create vault.db 0600 before SQLite opens it: SQLite gives -wal/-shm the database's mode
    final db = File(paths.database);
    if (!db.existsSync()) {
      db.createSync();
      restrictPermissions(db.path);
    }
    final l = await Liso.open(LisoConfig(
      store: SqliteLocalStore(paths.database),
      keyStore: keys,
      serverUrl: serverUrl,
      platform: DevicePlatform.cli,
      deviceName: deviceName,
      httpClient: overrides.httpClient,
      kdf: overrides.kdf ?? const LisoKdfConfig(),
      connectSocket: false,
      packs: packs,
    ));
    for (final f in [paths.database, '${paths.database}-wal', '${paths.database}-shm', '${paths.database}-journal']) {
      if (File(f).existsSync()) restrictPermissions(f);
    }
    await _expireHumanSession(l);
    _syncSub = l.syncEvents.listen((e) {
      if (e is SyncError) {
        final err = mapError(e.error, debug: debug);
        syncWarnings.add(err.message);
      }
    });
    return _liso = l;
  }

  /// Opens and requires an account on this device.
  Future<Liso> requireAccount() async {
    final l = await open();
    if (!l.hasAccount) {
      throw const CliException(
        ExitCodes.notLoggedIn,
        'not logged in: run `liso login` (or `liso init` to create an account)',
      );
    }
    return l;
  }

  /// Ends the human session slot once it is past its absolute or idle lifetime (any CLI run
  /// enforces this, so an expired key stops working even outside `liso`).
  Future<void> _expireHumanSession(Liso l) async {
    final acc = l.account;
    final wrapped = acc?.biometricWrappedAmk;
    if (acc == null || wrapped == null) return;
    final meta = HumanSessionMeta.load(paths.sessionMeta);
    if (meta == null || meta.slot != slotFingerprint(wrapped)) return; // unknown slot: refused in unlocked()
    final reason = meta.expiredReason(
      nowMs,
      absoluteSeconds: config.session.absoluteSeconds,
      idleSeconds: config.session.idleSeconds,
    );
    if (reason != null) {
      _expiredReason = reason;
      await l.disableBiometric();
      _deleteQuietly(paths.sessionMeta);
    }
  }

  String? _expiredReason;

  static void _deleteQuietly(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } on Object {
      // best effort
    }
  }

  /// Opens and unlocks with the session key from `LISO_SESSION` / `--session`.
  Future<Liso> unlocked() async {
    final l = await requireAccount();
    if (l.isUnlocked) return l;
    if (looksLikeAgentToken(sessionText)) {
      throw const CliException(
        ExitCodes.denied,
        'this is an agent token for `liso mcp`; CLI commands need a session from `liso unlock`',
      );
    }
    if (_expiredReason != null) {
      throw CliException(ExitCodes.locked, 'session expired ($_expiredReason): run `liso unlock` again');
    }
    if (sessionText == null) {
      throw const CliException(
        ExitCodes.locked,
        'vault is locked: run `liso unlock` and export LISO_SESSION (or pass --session)',
      );
    }
    if (decodeSessionKey(sessionText) == null) {
      throw const CliException(ExitCodes.locked, 'LISO_SESSION is not a valid session key');
    }
    final wrapped = l.account!.biometricWrappedAmk;
    final meta = HumanSessionMeta.load(paths.sessionMeta);
    if (wrapped == null || meta == null || meta.slot != slotFingerprint(wrapped)) {
      throw const CliException(
        ExitCodes.locked,
        'session key is invalid or was ended by `liso lock`: run `liso unlock` again',
      );
    }
    final ok = await l.unlockWithBiometric();
    if (!ok) {
      throw const CliException(
        ExitCodes.locked,
        'session key is invalid or was ended by `liso lock`: run `liso unlock` again',
      );
    }
    meta.lastUsedAt = nowMs;
    try {
      meta.save(paths.sessionMeta);
    } on Object {
      // idle tracking is best effort
    }
    warnSync();
    return l;
  }

  /// Issues a new session key for the unlocked vault (ends older sessions).
  Future<String> issueSession() async {
    final l = await open();
    await l.enableBiometric();
    final k = _keys!.takeIssuedSessionKey();
    if (k == null) throw const CliException(ExitCodes.error, 'could not create a session');
    final now = nowMs;
    HumanSessionMeta(slot: slotFingerprint(l.account!.biometricWrappedAmk!), issuedAt: now, lastUsedAt: now)
        .save(paths.sessionMeta);
    _expiredReason = null;
    try {
      return encodeSessionKey(k);
    } finally {
      cr.wipe(k);
    }
  }

  // ---------------------------------------------------------------- agent tokens

  AgentRegistry get agents => AgentRegistry(paths.agents);

  /// Creates an agent token for [profile] (needs an unlocked human session).
  Future<(AgentSlot, String)> issueAgentToken(McpProfile profile, Duration ttl) async {
    final l = await unlocked();
    final now = nowMs;
    final (slot, token) = AgentSlot.create(
      accountId: l.accountId,
      amk: l.keys.amk,
      profile: profile.name,
      policy: profile.policyHash,
      now: now,
      ttl: ttl,
    );
    final reg = agents;
    reg.save([...reg.prune(now), slot]);
    try {
      return (slot, token.encode());
    } finally {
      cr.wipe(token.key);
    }
  }

  /// Opens the vault with an agent token for `liso mcp`. Returns the profile it is bound to.
  /// Throws [CliException] when the token is unknown, revoked, expired or its profile changed.
  Future<(Liso, McpProfile, AgentSlot)> unlockedAgent(String tokenText, {String? profileName}) async {
    final l = await requireAccount();
    final token = decodeAgentToken(tokenText) ??
        (throw const CliException(ExitCodes.locked, 'LISO_AGENT_TOKEN is not a valid agent token'));
    try {
      final slot = agents.prune(nowMs).where((s) => s.id == token.id).firstOrNull ??
          (throw const CliException(
            ExitCodes.locked,
            'the agent token is unknown, expired or revoked: create one with `liso mcp token create`',
          ));
      if (profileName != null && profileName != slot.profile) {
        throw CliException(ExitCodes.denied, 'this agent token is for profile "${slot.profile}", not "$profileName"');
      }
      final profile = slot.profile == McpProfile.defaultProfile.name && !config.profiles.containsKey(slot.profile)
          ? McpProfile.defaultProfile
          : config.profiles[slot.profile] ??
              (throw CliException(ExitCodes.locked, 'the profile "${slot.profile}" of this agent token was removed'));
      if (profile.policyHash != slot.policy) {
        throw const CliException(
          ExitCodes.locked,
          'the profile changed after this agent token was made: create a new one with `liso mcp token create`',
        );
      }
      if (l.isUnlocked) return (l, profile, slot);
      final Uint8List amk;
      try {
        amk = slot.open(l.accountId, token);
      } on StateError catch (e) {
        throw CliException(ExitCodes.locked, 'agent token rejected: ${e.message}');
      }
      cr.wipe(amk);
      // Open through the SDK's biometric path with the agent slot swapped in (memory only),
      // so no AMK handling is duplicated here. The stored human slot is never changed.
      final acc = l.account!;
      final human = acc.biometricWrappedAmk;
      final keys = _keys!..useSessionKey(token.key);
      try {
        acc.biometricWrappedAmk = slot.wrapped;
        if (!await l.unlockWithBiometric()) {
          throw const CliException(ExitCodes.locked, 'agent token rejected');
        }
      } finally {
        acc.biometricWrappedAmk = human;
        keys.wipe();
      }
      warnSync();
      return (l, profile, slot);
    } finally {
      cr.wipe(token.key);
    }
  }

  /// Prints (to stderr) and clears the sync failures seen so far.
  void warnSync() {
    for (final w in syncWarnings) {
      printer.note('warning: sync failed ($w); using local data');
    }
    syncWarnings.clear();
  }

  /// Reads a secret: `--<name>env VAR`, `--<name>file PATH`, else a hidden prompt.
  Future<String> secret({
    required String prompt,
    String? envVar,
    String? file,
    bool confirm = false,
    String what = 'password',
  }) async {
    if (envVar != null) {
      final v = io.env[envVar];
      if (v == null || v.isEmpty) {
        throw CliException(ExitCodes.usage, 'environment variable $envVar is not set');
      }
      return v;
    }
    if (file != null) {
      final f = File(file);
      if (!f.existsSync()) throw CliException(ExitCodes.usage, '$what file not found');
      final lines = f.readAsLinesSync();
      if (lines.isEmpty || lines.first.isEmpty) {
        throw CliException(ExitCodes.usage, '$what file is empty');
      }
      return lines.first;
    }
    if (!canPrompt) {
      throw CliException(
        ExitCodes.usage,
        '$what required: pass it through an environment variable or file (--nointeraction is set)',
      );
    }
    io.err.write('$prompt: ');
    final v = await io.readLine(hidden: true);
    if (v == null || v.isEmpty) throw CliException(ExitCodes.usage, 'no $what entered');
    if (confirm) {
      io.err.write('Repeat $what: ');
      final again = await io.readLine(hidden: true);
      if (again != v) throw CliException(ExitCodes.usage, '${what}s do not match');
    }
    return v;
  }

  /// Asks a yes/no question (false without a prompt).
  Future<bool> confirm(String question) async {
    if (!canPrompt) return false;
    io.err.write('$question [y/N]: ');
    final a = (await io.readLine())?.trim().toLowerCase();
    return a == 'y' || a == 'yes';
  }

  Future<void> close() async {
    await _syncSub?.cancel();
    final l = _liso;
    _liso = null;
    if (l != null) await l.close();
    _keys?.wipe();
  }
}
