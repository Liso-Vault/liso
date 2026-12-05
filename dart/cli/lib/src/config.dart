// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:path/path.dart' as p;

import 'mcp/approval.dart' show ApprovalAction;
import 'windows.dart' show restrictToCurrentUser;

/// Where the CLI keeps its state. Override with `--config-dir` or `LISO_CONFIG_DIR`.
///
/// - Linux and other Unix: `$XDG_CONFIG_HOME/liso` or `~/.config/liso`
/// - macOS: `~/Library/Application Support/liso`
/// - Windows: `%APPDATA%\liso`
String defaultConfigDir(Map<String, String> env) {
  final o = env['LISO_CONFIG_DIR'];
  if (o != null && o.isNotEmpty) return o;
  if (Platform.isWindows) {
    final appData = env['APPDATA'] ?? p.join(env['USERPROFILE'] ?? '.', 'AppData', 'Roaming');
    return p.join(appData, 'liso');
  }
  final home = env['HOME'] ?? '.';
  if (Platform.isMacOS) return p.join(home, 'Library', 'Application Support', 'liso');
  final xdg = env['XDG_CONFIG_HOME'];
  return p.join(xdg != null && xdg.isNotEmpty ? xdg : p.join(home, '.config'), 'liso');
}

/// Where the desktop-app approval files live (the pairing key and the app's endpoint file).
///
/// On Windows with the default config directory this is `%LOCALAPPDATA%\Liso`: per machine
/// (not in the roaming profile) and private to the user. Everywhere else, and with
/// `--config-dir` / `LISO_CONFIG_DIR`, it is the config directory itself. The desktop app
/// applies the same rule (`approvalDirFor` in client/lib/features/agents/agent_bridge.dart).
String approvalDirFor(String configDir, Map<String, String> env, {bool? windows}) {
  final win = windows ?? Platform.isWindows;
  final local = env['LOCALAPPDATA'];
  final custom = env['LISO_CONFIG_DIR'];
  if (!win || local == null || local.isEmpty || (custom != null && custom.isNotEmpty)) return configDir;
  final ctx = p.Context(style: p.Style.windows);
  final appData = env['APPDATA'] ?? ctx.join(env['USERPROFILE'] ?? '.', 'AppData', 'Roaming');
  if (!ctx.equals(configDir, ctx.join(appData, 'liso'))) return configDir;
  return ctx.join(local, 'Liso');
}

/// Files inside the config directory.
///
/// | file | contents |
/// |---|---|
/// | `config.json` | server URL or local-only, MCP profiles, approval and session settings (no secrets) |
/// | `vault.db` | SQLite: account bundle (wrapped keys), vault records (ciphertext), sync state, and the AMK wrapped under the current session key |
/// | `session.json` | when the current session was issued and last used (no key material) |
/// | `agents.json` | agent slots for `liso mcp`: the AMK wrapped under each agent token's key |
/// | `approval-link.key` | the pairing key shared with the desktop app for IPC approvals (0600; on Windows in [CliPaths.approvalDir], private to the user) |
/// | `device-keys.json` | this device's Ed25519 signing seed (mode 0600; authenticates the device to the sync server, cannot decrypt the vault) |
/// | `audit.jsonl` | the hash-chained MCP audit log (no secret values) |
/// | `audit-anchor.json` | seq and hash of the audit log's last entry, MACed, to catch truncation and rollback |
/// | `audit-anchor.key` | the key for that MAC (0600; on Windows private to the user) |
/// | `packs/` | packs installed with `liso pack install` |
class CliPaths {
  CliPaths(this.dir, {String? approvalDir}) : approvalDir = approvalDir ?? dir;

  final String dir;

  /// See [approvalDirFor]: the config directory, or `%LOCALAPPDATA%\Liso` on Windows.
  final String approvalDir;
  String get configFile => p.join(dir, 'config.json');
  String get database => p.join(dir, 'vault.db');
  String get deviceKeys => p.join(dir, 'device-keys.json');
  String get auditLog => p.join(dir, 'audit.jsonl');
  String get packsDir => p.join(dir, 'packs');
  String get runDir => p.join(dir, 'run');
  String get sessionMeta => p.join(dir, 'session.json');
  String get agents => p.join(dir, 'agents.json');
  String get approvalKey => p.join(approvalDir, 'approval-link.key');

  /// Where the desktop app puts its approval socket (POSIX) or endpoint file (Windows).
  String get approvalRunDir => p.join(approvalDir, 'run');

  /// Creates the directory with owner-only permissions.
  void ensure() {
    final d = Directory(dir);
    if (!d.existsSync()) d.createSync(recursive: true);
    restrictPermissions(dir, directory: true);
  }

  /// Creates [approvalDir] (when it differs from [dir]) with owner-only permissions.
  void ensureApprovalDir() {
    ensure();
    if (approvalDir == dir) return;
    final d = Directory(approvalDir);
    if (!d.existsSync()) d.createSync(recursive: true);
    restrictPermissions(approvalDir, directory: true);
  }
}

/// chmod 700 / 600 on POSIX; on Windows, owner = this user and a protected DACL that grants only
/// this user access (directories: inherited by new children). Best effort.
void restrictPermissions(String path, {bool directory = false}) {
  if (Platform.isWindows) {
    restrictToCurrentUser(path, directory: directory);
    return;
  }
  try {
    Process.runSync('chmod', [directory ? '700' : '600', path]);
  } on Object {
    // best effort
  }
}

/// When `liso mcp` (and `liso serve`) asks the user before a tool runs (PLAN §9.3).
enum ApprovalMode {
  /// Every secret read and every write prompts (profiles stored without a mode).
  each('each'),

  /// The first read or write of each item prompts once per server session; creates, destructive,
  /// sharing and breach checks always prompt.
  firstUse('first-use'),

  /// Reads within scope are free; writes, destructive and sharing actions prompt.
  writes('writes'),

  /// Trusted mode: nothing prompts. Scope, permission flags, the audit log, token expiry and the
  /// hard key-material block still apply.
  none('none');

  const ApprovalMode(this.wire);
  final String wire;

  static ApprovalMode parse(String s) => values.firstWhere(
    (m) => m.wire == s,
    orElse: () => throw FormatException('approval mode must be each, first-use, writes or none (got "$s")'),
  );
}

/// Which requests of a profile the user's other devices may approve (`--remote-approve`,
/// plan §6.6). Local approvers (desktop app, native dialog) always race too.
enum RemoteApproveScope {
  /// Local approvers only (profiles saved without the setting).
  none('none'),

  /// Secret reads.
  reads('reads'),

  /// Reads and changes to existing items (the default for new profiles). Creates, deletes,
  /// sharing, `exec` and online checks stay local.
  writes('writes'),

  /// Every request.
  all('all');

  const RemoteApproveScope(this.wire);
  final String wire;

  static RemoteApproveScope parse(String s) => values.firstWhere(
    (m) => m.wire == s,
    orElse: () => throw FormatException('--remote-approve must be none, reads, writes or all (got "$s")'),
  );

  /// Whether a request for [a] may be approved remotely.
  bool covers(ApprovalAction a) => switch (this) {
    none => false,
    reads => a == ApprovalAction.read,
    writes => a == ApprovalAction.read || a == ApprovalAction.write,
    all => true,
  };
}

/// An agent profile for `liso mcp --profile <name>`: what an MCP client may see and do.
class McpProfile {
  McpProfile({
    required this.name,
    this.vaults = const [],
    this.folders = const [],
    this.tags = const [],
    this.read = true,
    this.write = false,
    this.delete = false,
    this.files = false,
    this.share = false,
    this.exec = false,
    this.approval = ApprovalMode.each,
    this.fileDir,
    this.ttlSeconds,
    this.createdAt,
    this.elicitation = false,
    this.approveForMaxSeconds,
    this.remoteApprove = RemoteApproveScope.none,
  });

  factory McpProfile.fromJson(String name, Map<String, Object?> j) => McpProfile(
    name: name,
    vaults: _strings(j['vaults']),
    folders: _strings(j['folders']),
    tags: _strings(j['tags']),
    read: j['read'] as bool? ?? true,
    write: j['write'] as bool? ?? false,
    delete: j['delete'] as bool? ?? false,
    files: j['files'] as bool? ?? false,
    share: j['share'] as bool? ?? false,
    exec: j['exec'] as bool? ?? false,
    approval: _mode(j['approval']),
    fileDir: j['file_dir'] as String?,
    ttlSeconds: (j['ttl_seconds'] as num?)?.toInt(),
    createdAt: (j['created_at'] as num?)?.toInt(),
    elicitation: j['elicitation'] as bool? ?? false,
    approveForMaxSeconds: (j['approve_for_max_seconds'] as num?)?.toInt(),
    remoteApprove: _remote(j['remote_approve']),
  );

  /// The profile used when `liso mcp` runs without `--profile`: every vault, read only.
  static McpProfile get defaultProfile => McpProfile(name: 'default');

  final String name;

  /// Allowed vault ids (empty: all vaults).
  final List<String> vaults;

  /// Allowed folder ids or names (empty: any folder, including none).
  final List<String> folders;

  /// Items must carry at least one of these tags (empty: no tag restriction).
  final List<String> tags;

  /// Read secret values (`get_secret`, `get_item` secrets, `get_totp`, `health_report`, ...).
  final bool read;

  /// Create, change, trash, restore and move items and folders.
  final bool write;

  /// Delete items permanently and remove shared-vault members (`--delete`).
  final bool delete;

  /// Encrypted files: list, download, upload, rename and move (`--files`).
  final bool files;

  /// Shared-vault members: list, invite and change roles (`--share`).
  final bool share;

  /// `run_with_secrets` (`--exec`).
  final bool exec;

  /// When the user is asked; see [ApprovalMode].
  final ApprovalMode approval;

  /// Directory `get_file` may write to and `upload_file` may read from (null: base64 only).
  final String? fileDir;

  /// Maximum lifetime of one `liso mcp` session with this profile; null: no limit.
  final int? ttlSeconds;
  final int? createdAt;

  /// Allow MCP elicitation as an approver (off by default: the MCP client draws that form, so a
  /// client that answers its own elicitation requests approves itself).
  final bool elicitation;

  /// Longest `liso mcp --approve-for` allowed with this profile; null: the flag is refused.
  final int? approveForMaxSeconds;

  /// Which requests the user's other devices may approve. Profiles saved without it: none.
  final RemoteApproveScope remoteApprove;

  /// A copy with another [remoteApprove] (`liso mcp profile set`).
  McpProfile withRemoteApprove(RemoteApproveScope scope) => McpProfile.fromJson(
    name,
    {...toJson(), 'remote_approve': scope.wire},
  );

  /// Whether scope limits apply (vault, folder or tag lists).
  bool get restricted => vaults.isNotEmpty || folders.isNotEmpty || tags.isNotEmpty;

  /// Hash of everything that limits an agent (scope, access, TTL, approval options). Agent
  /// tokens are bound to it, so editing the profile in `config.json` invalidates them.
  /// [remoteApprove] is left out: like the global approver settings it changes who may
  /// approve, not what the agent may do, so `liso mcp profile set --remote-approve` keeps the
  /// profile's agent tokens.
  String get policyHash {
    final j = toJson()
      ..remove('created_at')
      ..remove('remote_approve');
    final canonical = jsonEncode({for (final k in j.keys.toList()..sort()) k: j[k]});
    return cr.toBase64Url(cr.sha256(cr.utf8Bytes('liso-cli/agent-policy/v1\n$name\n$canonical'))).substring(0, 16);
  }

  /// Stored form. Options added after the first release are written only when they differ from
  /// their defaults, so the policy hash (and the agent tokens) of older profiles stay valid.
  Map<String, Object?> toJson() => {
    'vaults': vaults,
    'folders': folders,
    'tags': tags,
    'read': read,
    'write': write,
    if (delete) 'delete': true,
    if (files) 'files': true,
    if (share) 'share': true,
    if (exec) 'exec': true,
    if (approval != ApprovalMode.each) 'approval': approval.wire,
    'file_dir': ?fileDir,
    'ttl_seconds': ttlSeconds,
    'created_at': createdAt,
    'elicitation': elicitation,
    'approve_for_max_seconds': approveForMaxSeconds,
    if (remoteApprove != RemoteApproveScope.none) 'remote_approve': remoteApprove.wire,
  };

  /// Every option, for `profile show`, `status` and the desktop app.
  Map<String, Object?> toDisplayJson() => {
    'name': name,
    'vaults': vaults,
    'folders': folders,
    'tags': tags,
    'permissions': permissions,
    'approval': approval.wire,
    'file_dir': fileDir,
    'ttl_seconds': ttlSeconds,
    'created_at': createdAt,
    'elicitation': elicitation,
    'approve_for_max_seconds': approveForMaxSeconds,
    'remote_approve': remoteApprove.wire,
  };

  /// Granted permission flags, in a fixed order.
  List<String> get permissions => [
    if (read) 'read',
    if (write) 'write',
    if (delete) 'delete',
    if (files) 'files',
    if (share) 'share',
    if (exec) 'exec',
  ];

  static ApprovalMode _mode(Object? v) {
    if (v is! String) return ApprovalMode.each;
    try {
      return ApprovalMode.parse(v);
    } on FormatException {
      return ApprovalMode.each;
    }
  }

  static RemoteApproveScope _remote(Object? v) {
    if (v is! String) return RemoteApproveScope.none;
    try {
      return RemoteApproveScope.parse(v);
    } on FormatException {
      return RemoteApproveScope.none;
    }
  }

  static List<String> _strings(Object? v) =>
      v is List ? [for (final e in v) if (e is String) e] : const [];
}

/// Which approvers `liso mcp` may use, in order (PLAN §9.3). MCP elicitation is a per-profile
/// opt-in ([McpProfile.elicitation]); an old global `elicitation` key is ignored.
class ApprovalSettings {
  ApprovalSettings({this.desktopApp = true, this.nativeDialog = true});

  factory ApprovalSettings.fromJson(Map<String, Object?> j) => ApprovalSettings(
    desktopApp: j['desktop_app'] as bool? ?? true,
    nativeDialog: j['native_dialog'] as bool? ?? true,
  );

  bool desktopApp;
  bool nativeDialog;

  Map<String, Object?> toJson() => {
    'desktop_app': desktopApp,
    'native_dialog': nativeDialog,
  };
}

/// Lifetime of human sessions (`liso unlock`). 0 turns a limit off.
class SessionSettings {
  SessionSettings({this.absoluteSeconds = defaultAbsolute, this.idleSeconds = defaultIdle});

  factory SessionSettings.fromJson(Map<String, Object?> j) => SessionSettings(
    absoluteSeconds: (j['absolute_seconds'] as num?)?.toInt() ?? defaultAbsolute,
    idleSeconds: (j['idle_seconds'] as num?)?.toInt() ?? defaultIdle,
  );

  static const int defaultAbsolute = 12 * 3600;
  static const int defaultIdle = 2 * 3600;

  int absoluteSeconds;
  int idleSeconds;

  Map<String, Object?> toJson() => {'absolute_seconds': absoluteSeconds, 'idle_seconds': idleSeconds};
}

/// `config.json`. Holds no secrets.
class CliConfig {
  CliConfig({
    this.server,
    this.localOnly = false,
    Map<String, McpProfile>? profiles,
    ApprovalSettings? approvals,
    SessionSettings? session,
  }) : profiles = profiles ?? {},
       approvals = approvals ?? ApprovalSettings(),
       session = session ?? SessionSettings();

  factory CliConfig.fromJson(Map<String, Object?> j) {
    final mcp = j['mcp'] as Map<String, Object?>? ?? const {};
    final prof = mcp['profiles'] as Map<String, Object?>? ?? const {};
    return CliConfig(
      server: j['server'] as String?,
      localOnly: j['local_only'] as bool? ?? false,
      profiles: {
        for (final e in prof.entries)
          if (e.value is Map<String, Object?>)
            e.key: McpProfile.fromJson(e.key, e.value! as Map<String, Object?>),
      },
      approvals: ApprovalSettings.fromJson(
        mcp['approvals'] as Map<String, Object?>? ?? const {},
      ),
      session: SessionSettings.fromJson(j['session'] as Map<String, Object?>? ?? const {}),
    );
  }

  /// Sync server URL; null with [localOnly] false means not configured yet.
  String? server;
  bool localOnly;
  final Map<String, McpProfile> profiles;
  final ApprovalSettings approvals;
  final SessionSettings session;

  Map<String, Object?> toJson() => {
    'version': 1,
    'server': server,
    'local_only': localOnly,
    'session': session.toJson(),
    'mcp': {
      'profiles': {for (final e in profiles.entries) e.key: e.value.toJson()},
      'approvals': approvals.toJson(),
    },
  };

  static CliConfig load(CliPaths paths) {
    final f = File(paths.configFile);
    if (!f.existsSync()) return CliConfig();
    final j = jsonDecode(f.readAsStringSync());
    if (j is! Map<String, Object?>) return CliConfig();
    return CliConfig.fromJson(j);
  }

  void save(CliPaths paths) {
    paths.ensure();
    final tmp = File('${paths.configFile}.tmp');
    if (tmp.existsSync()) tmp.deleteSync();
    tmp.createSync();
    restrictPermissions(tmp.path);
    tmp.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(toJson()), flush: true);
    tmp.renameSync(paths.configFile);
  }
}

/// Parses `30s`, `15m`, `8h`, `7d` (or plain seconds).
Duration parseDuration(String s) {
  final m = RegExp(r'^(\d+)\s*([smhd]?)$').firstMatch(s.trim().toLowerCase());
  if (m == null) throw FormatException('bad duration "$s" (use 30s, 15m, 8h, 7d)');
  final n = int.parse(m.group(1)!);
  return switch (m.group(2)) {
    'm' => Duration(minutes: n),
    'h' => Duration(hours: n),
    'd' => Duration(days: n),
    _ => Duration(seconds: n),
  };
}
