// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:path/path.dart' as p;

import '../command.dart';
import '../config.dart';
import '../context.dart';
import '../mcp/approval.dart';
import '../output.dart';
import '../session.dart';
import '../windows.dart' show windowsPathTrusted;
import 'account.dart' show defaultLisoCloudUrl, runQrPairing;
import 'agent_runtime.dart';

/// MCP clients `liso mcp setup` knows.
const List<String> mcpClients = [
  'claude-code',
  'claude-desktop',
  'cursor',
  'codex',
  'vscode',
  'windsurf',
];

/// Where [client] keeps its user-level MCP configuration.
///
/// Windows: the user's home is `%USERPROFILE%` (a `HOME` set by Git Bash or MSYS is ignored,
/// since the clients use the Windows profile), and per-app settings are under `%APPDATA%`.
/// Claude Desktop installed from the Microsoft Store (MSIX) keeps its file under
/// `%LOCALAPPDATA%\Packages\Claude_*\LocalCache\Roaming\Claude`; that path is used when it exists
/// and the plain `%APPDATA%\Claude` one does not ([exists] replaces the file check in tests).
String clientConfigPath(
  String client,
  Map<String, String> env, {
  bool? windows,
  bool Function(String path)? exists,
  List<String> Function(String dir)? listDirs,
}) {
  final win = windows ?? Platform.isWindows;
  final pc = win ? p.windows : p.context;
  final home = win
      ? env['USERPROFILE'] ?? env['HOME'] ?? '.'
      : env['HOME'] ?? env['USERPROFILE'] ?? '.';
  final appData = env['APPDATA'] ?? pc.join(home, 'AppData', 'Roaming');
  final xdgConfig = env['XDG_CONFIG_HOME'] ?? pc.join(home, '.config');
  final isMac = !win && Platform.isMacOS;
  return switch (client) {
    'claude-code' => pc.join(home, '.claude.json'),
    'claude-desktop' =>
      isMac
          ? pc.join(
              home,
              'Library',
              'Application Support',
              'Claude',
              'claude_desktop_config.json',
            )
          : win
          ? _claudeDesktopWindows(
              env,
              appData,
              exists ?? (x) => File(x).existsSync(),
              listDirs ?? _listDirs,
            )
          : pc.join(xdgConfig, 'Claude', 'claude_desktop_config.json'),
    'cursor' => pc.join(home, '.cursor', 'mcp.json'),
    'windsurf' => pc.join(home, '.codeium', 'windsurf', 'mcp_config.json'),
    'vscode' =>
      isMac
          ? pc.join(
              home,
              'Library',
              'Application Support',
              'Code',
              'User',
              'mcp.json',
            )
          : win
          ? pc.join(appData, 'Code', 'User', 'mcp.json')
          : pc.join(xdgConfig, 'Code', 'User', 'mcp.json'),
    'codex' => pc.join(
      env['CODEX_HOME'] ?? pc.join(home, '.codex'),
      'config.toml',
    ),
    _ => throw ArgumentError(client),
  };
}

List<String> _listDirs(String dir) {
  try {
    return [
      for (final e in Directory(dir).listSync(followLinks: false))
        if (e is Directory) e.path,
    ];
  } on Object {
    return const [];
  }
}

String _claudeDesktopWindows(
  Map<String, String> env,
  String appData,
  bool Function(String path) exists,
  List<String> Function(String dir) listDirs,
) {
  final plain = p.windows.join(appData, 'Claude', 'claude_desktop_config.json');
  final local = env['LOCALAPPDATA'];
  if (exists(plain) || local == null || local.isEmpty) return plain;
  for (final pkg in listDirs(p.windows.join(local, 'Packages'))) {
    if (!p.windows.basename(pkg).startsWith('Claude_')) continue;
    final f = p.windows.join(
      pkg,
      'LocalCache',
      'Roaming',
      'Claude',
      'claude_desktop_config.json',
    );
    if (exists(f)) return f;
  }
  return plain;
}

/// The command that runs this `liso` (the compiled binary, else `liso` on PATH).
String lisoCommandPath() {
  final exe = Platform.resolvedExecutable;
  final base = p.basenameWithoutExtension(exe);
  return base == 'dart' || base == 'dartaotruntime' ? 'liso' : exe;
}

/// One server entry: command, args and env for [client].
class McpServerEntry {
  McpServerEntry({
    required this.command,
    required this.args,
    required this.env,
  });
  final String command;
  final List<String> args;
  final Map<String, String> env;

  Map<String, Object?> json(String client) => {
    if (client == 'vscode' || client == 'claude-code') 'type': 'stdio',
    'command': command,
    'args': args,
    if (env.isNotEmpty) 'env': env,
  };
}

/// The config text (JSON or TOML) for [client], ready to paste.
String clientSnippet(String client, McpServerEntry e, {String name = 'liso'}) {
  if (client == 'codex') return codexSection(name, e);
  final key = client == 'vscode' ? 'servers' : 'mcpServers';
  return const JsonEncoder.withIndent('  ').convert({
    key: {name: e.json(client)},
  });
}

String _toml(String s) =>
    jsonEncode(s); // TOML basic strings use JSON-compatible escapes

/// `[mcp_servers.<name>]` for Codex's `config.toml`.
String codexSection(String name, McpServerEntry e) {
  final b = StringBuffer()
    ..writeln('[mcp_servers.$name]')
    ..writeln('command = ${_toml(e.command)}')
    ..writeln('args = [${e.args.map(_toml).join(', ')}]');
  if (e.env.isNotEmpty) {
    b.writeln(
      'env = { ${e.env.entries.map((x) => '${x.key} = ${_toml(x.value)}').join(', ')} }',
    );
  }
  return b.toString();
}

/// Merges the entry into existing config [text] for [client]; returns the new text.
String mergeClientConfig(
  String client,
  String? text,
  McpServerEntry e, {
  String name = 'liso',
}) {
  if (client == 'codex') {
    final lines = const LineSplitter().convert(text ?? '');
    final out = <String>[];
    var skip = false;
    for (final l in lines) {
      final t = l.trim();
      if (t.startsWith('[')) {
        skip =
            t == '[mcp_servers.$name]' || t.startsWith('[mcp_servers.$name.');
      }
      if (!skip) out.add(l);
    }
    while (out.isNotEmpty && out.last.trim().isEmpty) {
      out.removeLast();
    }
    return '${out.isEmpty ? '' : '${out.join('\n')}\n\n'}${codexSection(name, e)}';
  }
  Map<String, Object?> j = {};
  if (text != null && text.trim().isNotEmpty) {
    final d = jsonDecode(text);
    if (d is! Map<String, Object?>) {
      throw const FormatException('the config file is not a JSON object');
    }
    j = d;
  }
  final key = client == 'vscode' ? 'servers' : 'mcpServers';
  final servers = j[key] is Map<String, Object?>
      ? Map<String, Object?>.of(j[key]! as Map<String, Object?>)
      : <String, Object?>{};
  servers[name] = e.json(client);
  j[key] = servers;
  return '${const JsonEncoder.withIndent('  ').convert(j)}\n';
}

ArgResults _parse(
  LisoCommand c,
  ArgParser parser,
  List<String> args,
  String usage,
) {
  try {
    final r = parser.parse(args);
    if (r.rest.isNotEmpty) c.usageException('$usage\n${parser.usage}');
    return r;
  } on FormatException catch (e) {
    c.usageException('${e.message}\n$usage\n${parser.usage}');
  }
}

/// Detects which supported MCP clients appear to be installed on this machine.
List<String> detectInstalledClients(
  Map<String, String> env, {
  bool? windows,
  bool Function(String path)? exists,
  bool Function(String path)? dirExists,
  List<String> Function(String dir)? listDirs,
}) {
  final fileExists = exists ?? (x) => File(x).existsSync();
  final dExists = dirExists ?? (x) => Directory(x).existsSync();
  final win = windows ?? Platform.isWindows;
  final pc = win ? p.windows : p.context;
  final home = win
      ? env['USERPROFILE'] ?? env['HOME'] ?? '.'
      : env['HOME'] ?? env['USERPROFILE'] ?? '.';
  final found = <String>[];
  for (final client in mcpClients) {
    final cfg = clientConfigPath(
      client,
      env,
      windows: win,
      exists: fileExists,
      listDirs: listDirs,
    );
    final installed = switch (client) {
      'claude-code' => fileExists(cfg) || dExists(pc.join(home, '.claude')),
      'claude-desktop' => fileExists(cfg) || dExists(pc.dirname(cfg)),
      'cursor' => fileExists(cfg) || dExists(pc.dirname(cfg)),
      'codex' => fileExists(cfg) || dExists(pc.dirname(cfg)),
      'vscode' => fileExists(cfg) || dExists(pc.dirname(cfg)),
      'windsurf' => fileExists(cfg) || dExists(pc.dirname(cfg)),
      _ => false,
    };
    if (installed) found.add(client);
  }
  return found;
}

/// Ensures the vault is signed in and unlocked for interactive setup commands:
/// - If not logged in yet (and interactive): pairs via QR inline (defaulting to Liso Cloud).
/// - If locked (and interactive): prompts once for the master password in memory.
/// No `liso config server`, separate `liso login --qr`, or `export LISO_SESSION` needed.
Future<Liso> _ensureUnlockedInteractive(CliContext ctx) async {
  var l = await ctx.open();
  if (!l.hasAccount) {
    if (!ctx.canPrompt || !ctx.io.stdinIsTerminal) {
      return ctx.requireAccount();
    }
    if (ctx.config.server == null && !ctx.config.localOnly) {
      ctx.config
        ..server = defaultLisoCloudUrl
        ..localOnly = false;
      ctx.config.save(ctx.paths);
      await ctx.close();
      l = await ctx.open();
    }
    if (ctx.config.localOnly || ctx.config.server == null) {
      return ctx.requireAccount();
    }
    ctx.io.err.writeln(
      'Not signed in yet — starting QR device pairing with ${ctx.config.server}...',
    );
    await runQrPairing(ctx, l);
    ctx.io.err.writeln('Paired as ${l.lisoId}.');
    return l;
  }
  if (l.isUnlocked) return l;
  if (ctx.sessionText != null) return ctx.unlocked();
  if (!ctx.canPrompt || !ctx.io.stdinIsTerminal) return ctx.unlocked();
  ctx.io.err.write('Master password: ');
  final pw = await ctx.io.readLine(hidden: true);
  if (pw == null || pw.isEmpty) {
    throw const CliException(ExitCodes.denied, 'cancelled');
  }
  await l.unlockWithPassword(pw);
  return l;
}

/// Ensures `approval-link.key` exists so the Liso desktop app can link without a separate command.
Future<({String path, bool created})> _ensureApprovalKey(CliContext ctx) async {
  await cr.ready();
  ctx.paths.ensureApprovalDir();
  final path = ctx.paths.approvalKey;
  if (loadApprovalKey(path) != null) {
    return (path: path, created: false);
  }
  final key = cr.randomBytes(approvalKeyLength);
  try {
    writePrivateFile(path, '${cr.toBase64Url(key)}\n');
  } finally {
    cr.wipe(key);
  }
  return (path: path, created: true);
}

/// Writes a newly issued agent token into `<configDir>/tokens/<profile>.token` (mode 0600).
String _saveManagedTokenFile(CliContext ctx, String profileName, String token) {
  final dir = Directory(p.join(ctx.paths.dir, 'tokens'));
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
    restrictPermissions(dir.path, directory: true);
  }
  final path = p.join(dir.path, '$profileName.token');
  writePrivateFile(path, '$token\n');
  return path;
}

/// `liso mcp connect`: one-command zero-friction setup for installed AI apps.
Future<int> mcpConnect(LisoCommand c, List<String> args) async {
  final parser = ArgParser()
    ..addMultiOption(
      'client',
      allowed: [...mcpClients, 'auto'],
      help: 'AI app(s) to connect (default: auto-detect installed apps).',
    )
    ..addOption(
      'profile',
      defaultsTo: 'agent',
      help: 'Agent profile name (default: agent).',
    )
    ..addFlag(
      'read-only',
      negatable: false,
      help: 'Create a read-only profile (default: read + write with first-use approval).',
    )
    ..addFlag(
      'exec',
      negatable: false,
      help: 'Allow run_with_secrets, http_with_secrets, inject_secrets and sign_data.',
    )
    ..addFlag('files', negatable: false, help: 'Allow encrypted file tools.')
    ..addOption(
      'file-dir',
      help: 'Folder on disk for file tools and inject_secrets.',
      valueHelp: 'DIR',
    )
    ..addFlag(
      'share',
      negatable: false,
      help: 'Allow shared-vault member and contact tools.',
    )
    ..addFlag(
      'delete',
      negatable: false,
      help: 'Allow permanent deletes (needs write).',
    )
    ..addOption(
      'approval',
      allowed: ['each', 'first-use', 'writes', 'none'],
      defaultsTo: 'first-use',
      help: 'Approval mode for a newly created profile (default: first-use).',
    )
    ..addOption(
      'remote-approve',
      allowed: RemoteApproveScope.values.map((v) => v.wire),
      defaultsTo: 'writes',
      help:
          'For a newly created profile: which requests your phone and other Liso '
          'devices may approve (none, reads, writes = reads and edits, all).',
    )
    ..addOption(
      'ttl',
      defaultsTo: '30d',
      help: 'Agent token lifetime (default 30d).',
    )
    ..addOption('command', help: 'Path of the liso binary (default: this one).')
    ..addOption(
      'name',
      defaultsTo: 'liso',
      help: 'Server name in client configs.',
    )
    ..addFlag(
      'yes',
      abbr: 'y',
      negatable: false,
      hide: true,
      help: 'Accepted for compatibility; connect never asks.',
    );
  const usage = 'liso mcp connect [--client <name|auto>] [options]';
  final r = _parse(c, parser, args, usage);
  final ctx = c.ctx;
  final out = c.out;

  final requested = (r['client'] as List<String>).toList();
  final List<String> targets;
  if (requested.isEmpty || requested.contains('auto')) {
    targets = detectInstalledClients(ctx.io.env);
    if (targets.isEmpty) {
      throw const CliException(
        ExitCodes.notFound,
        'no supported AI app config detected (claude-code, claude-desktop, cursor, codex, vscode, windsurf); '
        'pass --client <name> explicitly',
      );
    }
  } else {
    targets = requested.toSet().toList();
  }

  final name = r['name'] as String;
  if (!RegExp(r'^[A-Za-z0-9_-]{1,40}$').hasMatch(name)) {
    c.usageException('--name uses A-Z a-z 0-9 _ -');
  }
  final profileName = r['profile'] as String;
  if (!RegExp(r'^[A-Za-z0-9._-]{1,40}$').hasMatch(profileName)) {
    c.usageException('profile names use A-Z a-z 0-9 . _ -');
  }
  final Duration ttl;
  try {
    ttl = parseDuration(r['ttl'] as String);
  } on FormatException catch (e) {
    c.usageException(e.message);
  }
  final ApprovalMode approval;
  try {
    approval = ApprovalMode.parse(r['approval'] as String);
  } on FormatException catch (e) {
    c.usageException(e.message);
  }

  // 1. Unlock vault (inline password prompt if interactive, no LISO_SESSION export required)
  await _ensureUnlockedInteractive(ctx);

  // 2. Ensure profile exists (default: read + write, first-use approval)
  var prof = ctx.config.profiles[profileName];
  var createdProfile = false;
  if (prof == null) {
    final allowWrite = !(r['read-only'] as bool);
    final allowDelete = r['delete'] as bool;
    if (allowDelete && !allowWrite) {
      c.usageException('--delete cannot be combined with --read-only');
    }
    final fileDir = r['file-dir'] as String?;
    prof = McpProfile(
      name: profileName,
      read: true,
      write: allowWrite,
      delete: allowDelete,
      files: (r['files'] as bool) || fileDir != null,
      fileDir: fileDir == null ? null : Directory(fileDir).absolute.path,
      share: r['share'] as bool,
      exec: r['exec'] as bool,
      approval: approval,
      remoteApprove: RemoteApproveScope.parse(r['remote-approve'] as String),
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    ctx.config.profiles[profileName] = prof;
    ctx.config.save(ctx.paths);
    createdProfile = true;
  }

  // 3. Issue agent token into a private 0600 token file (never embedded in client config JSON)
  final (_, token) = await ctx.issueAgentToken(prof, ttl);
  final tokenFile = _saveManagedTokenFile(ctx, profileName, token);

  // 4. Ensure desktop-app approval pairing key exists
  final linkKey = await _ensureApprovalKey(ctx);

  // 5. Write configs for all detected clients, backing up each existing file
  final command = r['command'] as String? ?? lisoCommandPath();
  final entry = McpServerEntry(
    command: command,
    args: ['mcp', '--token-file', tokenFile],
    env: const {},
  );
  // Running `liso mcp connect` is the consent: no second y/N. Every existing config is backed
  // up first and the paths are listed, so the change is visible and reversible.
  if (!ctx.json) {
    ctx.io.err.writeln(
      'Connecting Liso (profile "$profileName", approval ${prof.approval.wire}) to:',
    );
    for (final client in targets) {
      ctx.io.err.writeln(
        '  - $client (${clientConfigPath(client, ctx.io.env)})',
      );
    }
  }

  final written = <Map<String, Object?>>[];
  final stamp = DateTime.now()
      .toUtc()
      .toIso8601String()
      .replaceAll(RegExp(r'[^0-9]'), '')
      .substring(0, 14);
  for (final client in targets) {
    final path = clientConfigPath(client, ctx.io.env);
    final f = File(path);
    final existing = f.existsSync() ? f.readAsStringSync() : null;
    final merged = mergeClientConfig(client, existing, entry, name: name);
    String? backup;
    if (existing != null) {
      backup = '$path.liso-backup-$stamp';
      File(backup).writeAsStringSync(existing, flush: true);
      restrictPermissions(backup);
    }
    f.parent.createSync(recursive: true);
    final tmp = File('$path.liso-tmp')..writeAsStringSync(merged, flush: true);
    if (existing != null && !Platform.isWindows) {
      try {
        Process.runSync('chmod', [
          (f.statSync().mode & 0x1ff).toRadixString(8),
          tmp.path,
        ]);
      } on Object {
        // best effort
      }
    }
    tmp.renameSync(path);
    written.add({'client': client, 'config_path': path, 'backup': ?backup});
  }

  out.result(
    {
      'connected': [for (final w in written) w['client']],
      'configs': written,
      'profile': profileName,
      'profile_created': createdProfile,
      'token_file': tokenFile,
      'approval_key_created': linkKey.created,
    },
    () {
      out.say('Connected Liso to: ${targets.join(', ')}');
      out.say(
        '  Profile:    $profileName (${prof!.write ? 'read + write' : 'read only'}, approval ${prof.approval.wire})',
      );
      out.say(
        '  Token file: $tokenFile (mode 0600; not stored in client configs)',
      );
      out.say(
        prof.remoteApprove == RemoteApproveScope.none
            ? '  Approvals:  on this computer only'
            : '  Approvals:  on this computer, and on phones or other devices with '
                  '"Approve agent requests" turned on (${prof.remoteApprove == RemoteApproveScope.all
                      ? 'every request'
                      : prof.remoteApprove == RemoteApproveScope.reads
                      ? 'reads'
                      : 'reads and edits'})',
      );
      if (written.any((w) => w['backup'] != null)) {
        out.say(
          '  Backups:    previous configs saved as <config>.liso-backup-$stamp',
        );
      }
      if (linkKey.created) {
        out.say(
          '  Desktop app: pairing key ready — click Link on Liso\'s AI Agents page for biometric approvals.',
        );
      }
      out.say('Restart your AI app and ask it: "Check my Liso status".');
    },
  );
  return 0;
}

/// `liso mcp setup --client <name> [--profile p] [--create-token | --token-file PATH] [--write]`.
Future<int> mcpSetup(LisoCommand c, List<String> args) async {
  final parser = ArgParser()
    ..addOption(
      'client',
      allowed: mcpClients,
      help: 'The MCP client to configure.',
    )
    ..addOption(
      'profile',
      help: 'Profile for --create-token (default "default").',
    )
    ..addFlag(
      'create-token',
      negatable: false,
      help: 'Create an agent token now (needs LISO_SESSION) and put it in the config.',
    )
    ..addOption(
      'token-file',
      help: 'Point the client at this token file (`liso mcp --token-file`), so the token is not in its config.',
      valueHelp: 'PATH',
    )
    ..addOption(
      'ttl',
      help: 'Lifetime of a created token (default 30d).',
      valueHelp: 'DURATION',
    )
    ..addOption(
      'approval',
      allowed: ['each', 'first-use', 'writes', 'none'],
      help:
          'Approval mode when --create-token creates a new --profile (read only). Recommended: first-use; '
          'writes for read-heavy automation. Asked interactively when omitted.',
    )
    ..addOption('command', help: 'Path of the liso binary (default: this one).')
    ..addOption(
      'name',
      defaultsTo: 'liso',
      help: 'Server name in the client config.',
    )
    ..addOption(
      'config-path',
      help: 'Client config file to write (default: the client\'s user config).',
      valueHelp: 'PATH',
    )
    ..addFlag(
      'write',
      negatable: false,
      help: 'Merge the entry into the client\'s config file (after a confirmation and a backup).',
    )
    ..addFlag(
      'yes',
      abbr: 'y',
      negatable: false,
      help: 'Do not ask before writing.',
    );
  const usage =
      'liso mcp setup --client <${'claude-code|claude-desktop|cursor|codex|vscode|windsurf'}> [options]';
  final r = _parse(c, parser, args, usage);
  final client =
      r['client'] as String? ??
      c.usageException('--client is required\n$usage\n${parser.usage}');
  final ctx = c.ctx;
  final out = c.out;
  if (r['create-token'] == true && r['token-file'] != null) {
    c.usageException('use --create-token or --token-file, not both');
  }
  final name = r['name'] as String;
  if (!RegExp(r'^[A-Za-z0-9_-]{1,40}$').hasMatch(name)) {
    c.usageException('--name uses A-Z a-z 0-9 _ -');
  }
  final command = r['command'] as String? ?? lisoCommandPath();
  final env = <String, String>{};
  final cmdArgs = <String>['mcp'];
  String? token;
  String profileName =
      r['profile'] as String? ?? McpProfile.defaultProfile.name;
  if (r['token-file'] case final String tf) {
    cmdArgs.addAll(['--token-file', File(tf).absolute.path]);
  } else if (r['create-token'] == true) {
    var prof =
        ctx.config.profiles[profileName] ??
        (profileName == McpProfile.defaultProfile.name
            ? McpProfile.defaultProfile
            : null);
    if (prof == null) {
      if (!RegExp(r'^[A-Za-z0-9._-]{1,40}$').hasMatch(profileName)) {
        c.usageException('profile names use A-Z a-z 0-9 . _ -');
      }
      await _ensureUnlockedInteractive(
        ctx,
      ); // unlock inline if interactive; else require LISO_SESSION
      var mode = r['approval'] as String?;
      if (mode == null && ctx.canPrompt && ctx.io.stdinIsTerminal) {
        ctx.io.err
          ..writeln('Approval mode for the new profile "$profileName":')
          ..writeln('  first-use  ask once per item per session (recommended)')
          ..writeln(
            '  writes     reads are free, changes ask (read-heavy automation)',
          )
          ..writeln('  each       ask for every secret read and every change')
          ..writeln('  none       never ask (trusted mode)');
        ctx.io.err.write('Mode [first-use]: ');
        final a = (await ctx.io.readLine())?.trim();
        mode = a == null || a.isEmpty ? 'first-use' : a;
      }
      final ApprovalMode approval;
      try {
        approval = ApprovalMode.parse(mode ?? 'first-use');
      } on FormatException catch (e) {
        c.usageException(e.message);
      }
      prof = McpProfile(
        name: profileName,
        approval: approval,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      ctx.config.profiles[profileName] = prof;
      ctx.config.save(ctx.paths);
      ctx.io.err.writeln(
        'Created MCP profile "$profileName" (read only, approval ${approval.wire}). '
        'Widen it with `liso mcp profile add $profileName --force ...`.',
      );
    }
    Duration ttl = const Duration(days: 30);
    if (r['ttl'] case final String t) {
      try {
        ttl = parseDuration(t);
      } on FormatException catch (e) {
        c.usageException(e.message);
      }
    }
    await _ensureUnlockedInteractive(ctx);
    final (_, t) = await ctx.issueAgentToken(prof, ttl);
    token = t;
    env['LISO_AGENT_TOKEN'] = t;
    await _ensureApprovalKey(ctx);
  } else {
    env['LISO_AGENT_TOKEN'] = '<agent token from `liso mcp token create`>';
  }
  final entry = McpServerEntry(command: command, args: cmdArgs, env: env);
  final snippet = clientSnippet(client, entry, name: name);
  final path =
      r['config-path'] as String? ?? clientConfigPath(client, ctx.io.env);
  final claudeCmd = client == 'claude-code'
      ? 'claude mcp add-json $name --scope user ${shellQuote(jsonEncode(entry.json(client)))}'
      : null;
  final profiles = ctx.config.profiles;
  final recommended = profiles.isEmpty
      ? 'Create a profile first, e.g.: liso mcp profile add agent --folder Agent --write --approval first-use\n'
            '  (first-use asks once per item per session; use --approval writes for read-heavy automation)'
      : null;
  if (!(r['write'] as bool)) {
    out.result(
      {
        'client': client,
        'config_path': path,
        'snippet': snippet,
        'entry': entry.json(client),
        'claude_command': ?claudeCmd,
        'token_created': token != null,
      },
      () {
        out.say('Add this to $path:');
        out.say('');
        out.say(snippet);
        if (claudeCmd != null) {
          out.say('Or run:');
          out.say('  $claudeCmd');
        }
        if (token == null && r['token-file'] == null) {
          out.say(
            'Replace the placeholder with a token from `liso mcp token create --profile <name>`, or rerun with '
            '--create-token (or --token-file) and --write.',
          );
        }
        if (recommended != null) out.say(recommended);
      },
    );
    return 0;
  }
  final f = File(path);
  final existing = f.existsSync() ? f.readAsStringSync() : null;
  final merged = mergeClientConfig(client, existing, entry, name: name);
  if (r['yes'] != true) {
    if (!ctx.canPrompt || !ctx.io.stdinIsTerminal) {
      throw const CliException(
        ExitCodes.denied,
        'not confirmed: pass --yes to write without asking',
      );
    }
    ctx.io.err.writeln(
      'This adds the "$name" server to $path${existing == null ? ' (new file)' : ' (a backup is kept)'}.',
    );
    if (token != null) {
      ctx.io.err.writeln('The file will hold an agent token; keep it private.');
    }
    if (!await ctx.confirm('Write it?')) {
      throw const CliException(ExitCodes.denied, 'not confirmed');
    }
  }
  String? backup;
  if (existing != null) {
    final stamp = DateTime.now()
        .toUtc()
        .toIso8601String()
        .replaceAll(RegExp(r'[^0-9]'), '')
        .substring(0, 14);
    backup = '$path.liso-backup-$stamp';
    File(backup).writeAsStringSync(existing, flush: true);
    restrictPermissions(backup);
  }
  f.parent.createSync(recursive: true);
  if (token != null) {
    writePrivateFile(path, merged);
  } else {
    final tmp = File('$path.liso-tmp')..writeAsStringSync(merged, flush: true);
    if (existing != null && !Platform.isWindows) {
      try {
        Process.runSync('chmod', [
          (f.statSync().mode & 0x1ff).toRadixString(8),
          tmp.path,
        ]);
      } on Object {
        // best effort
      }
    }
    tmp.renameSync(path);
  }
  out.result(
    {
      'client': client,
      'config_path': path,
      'written': true,
      'backup': backup,
      'token_created': token != null,
    },
    () {
      out.say(
        'Added "$name" to $path.${backup == null ? '' : ' Backup: $backup'}',
      );
      out.say(
        'Restart the client, then check with `liso mcp doctor --client $client`.',
      );
      if (recommended != null) out.say(recommended);
    },
  );
  return 0;
}

/// Quotes [s] as one argument: POSIX shells, or PowerShell on Windows (where `'` doubles).
String shellQuote(String s, {bool? windows}) => (windows ?? Platform.isWindows)
    ? "'${s.replaceAll("'", "''")}'"
    : "'${s.replaceAll("'", "'\\''")}'";

/// `liso mcp doctor [--client <name>] [--token-file PATH]`.
Future<int> mcpDoctor(LisoCommand c, List<String> args) async {
  final parser = ArgParser()
    ..addOption(
      'client',
      allowed: mcpClients,
      help: 'Only check this client\'s config.',
    )
    ..addOption(
      'config-path',
      help: 'Client config file to check.',
      valueHelp: 'PATH',
    )
    ..addOption(
      'token-file',
      help: 'Check the agent token in this file (default: \$LISO_AGENT_TOKEN).',
      valueHelp: 'PATH',
    );
  final r = _parse(c, parser, args, 'liso mcp doctor [--client <name>]');
  final ctx = c.ctx;
  final checks = <Map<String, Object?>>[];
  void add(String name, String status, String message) =>
      checks.add({'check': name, 'status': status, 'message': message});

  final l = await ctx.open();
  if (!l.hasAccount) {
    add(
      'account',
      'fail',
      'not logged in on this machine: run `liso login` or `liso init`',
    );
  } else {
    add(
      'account',
      'ok',
      'logged in as ${l.lisoId}${l.isLocalOnly ? ' (local-only)' : ''}',
    );
  }
  // human session (needed only to make tokens)
  final acc = l.account;
  final key = decodeSessionKey(ctx.sessionText);
  if (acc != null) {
    final open = key != null && sessionOpens(acc, key);
    add(
      'session',
      open ? 'ok' : 'info',
      open
          ? 'LISO_SESSION is valid (can create agent tokens)'
          : 'no valid LISO_SESSION (only needed to create tokens)',
    );
  }
  McpProfile? profile;
  final tokenText = agentTokenText(ctx, r['token-file'] as String?);
  if (tokenText == null) {
    add(
      'token',
      'warn',
      'no agent token in LISO_AGENT_TOKEN or --token-file (the MCP client passes it to `liso mcp`)',
    );
  } else if (acc == null) {
    add('token', 'fail', 'cannot check the token without an account');
  } else {
    try {
      final (_, prof, slot) = await ctx.unlockedAgent(tokenText);
      profile = prof;
      final days = (slot.expiresAt - ctx.nowMs) / 86400000;
      add(
        'token',
        days < 3 ? 'warn' : 'ok',
        'valid for profile "${prof.name}", expires ${DateTime.fromMillisecondsSinceEpoch(slot.expiresAt).toLocal()}'
            '${days < 3 ? ' (soon)' : ''}',
      );
    } on CliException catch (e) {
      add('token', 'fail', e.message);
    }
  }
  if (profile != null) {
    add(
      'profile',
      'ok',
      '"${profile.name}": permissions ${profile.permissions.isEmpty ? '(list only)' : profile.permissions.join(', ')}; '
          'approval ${profile.approval.wire}',
    );
  }
  // approvers
  final approvers = configuredApprovers(ctx);
  final available = <String>[];
  for (final a in approvers) {
    try {
      if (await a.isAvailable()) available.add(a.id);
    } on Object {
      // unavailable
    }
  }
  final linked = loadApprovalKey(ctx.paths.approvalKey) != null;
  final needsApprover =
      profile == null || profile.approval != ApprovalMode.none;
  if (available.isEmpty) {
    add(
      'approver',
      needsApprover ? 'warn' : 'ok',
      needsApprover
          ? 'no approver available (desktop app ${linked ? 'linked but not running' : 'not linked: `liso mcp link-app`'}; '
                'native dialog off or no display): calls that need approval will be denied'
          : 'no approver available (not needed: the profile is in trusted mode)',
    );
  } else {
    add('approver', 'ok', 'available: ${available.join(', ')}');
  }
  await _remoteDoctor(ctx, l, profile ?? McpProfile.defaultProfile, add);
  // client configs
  final clients = r['client'] == null ? mcpClients : [r['client']! as String];
  var anyClient = false;
  for (final client in clients) {
    final path =
        (r['config-path'] as String?) ?? clientConfigPath(client, ctx.io.env);
    final f = File(path);
    if (!f.existsSync()) {
      if (r['client'] != null) {
        add(
          'client:$client',
          'warn',
          'no config at $path: run `liso mcp setup --client $client --write`',
        );
      }
      continue;
    }
    final text = f.readAsStringSync();
    String? command;
    var hasToken = false;
    var tokenFileArg = false;
    if (client == 'codex') {
      final m = RegExp(
        r'^\[mcp_servers\.liso\]\s*$([\s\S]*?)(?=^\[|\Z)',
        multiLine: true,
      ).firstMatch(text);
      if (m != null) {
        command = RegExp(
          r'^command\s*=\s*"([^"]*)"',
          multiLine: true,
        ).firstMatch(m.group(1)!)?.group(1);
        hasToken = m.group(1)!.contains('la1.');
        tokenFileArg = m.group(1)!.contains('--token-file');
      }
    } else {
      try {
        final j = jsonDecode(text);
        final servers = j is Map
            ? j[client == 'vscode' ? 'servers' : 'mcpServers']
            : null;
        final e = servers is Map ? servers['liso'] : null;
        if (e is Map) {
          command = e['command'] as String?;
          final env = e['env'];
          hasToken =
              env is Map &&
              '${env['LISO_AGENT_TOKEN'] ?? ''}'.startsWith('la1.');
          tokenFileArg =
              e['args'] is List &&
              (e['args']! as List).contains('--token-file');
        }
      } on FormatException {
        add('client:$client', 'fail', '$path is not valid JSON');
        continue;
      }
    }
    if (command == null) {
      if (r['client'] != null) {
        add('client:$client', 'warn', 'no "liso" server in $path');
      }
      continue;
    }
    anyClient = true;
    final cmdOk = command == 'liso' || File(command).existsSync();
    if (!cmdOk) {
      add(
        'client:$client',
        'fail',
        'the configured command does not exist: $command',
      );
    } else if (!hasToken && !tokenFileArg) {
      add(
        'client:$client',
        'warn',
        'configured in $path, but no agent token (env LISO_AGENT_TOKEN or --token-file)',
      );
    } else {
      add('client:$client', 'ok', 'configured in $path');
      if (hasToken &&
          (Platform.isWindows
              ? !windowsPathTrusted(path)
              : f.statSync().mode & 0x3f != 0)) {
        add(
          'client:$client',
          'warn',
          Platform.isWindows
              ? '$path holds an agent token and other users may be able to read it (rerun `liso mcp setup --write` '
                    'to make it private, or remove other users in its Security settings)'
              : '$path holds an agent token and is readable by other users (chmod 600 it)',
        );
      }
    }
  }
  if (!anyClient && r['client'] == null) {
    add(
      'clients',
      'info',
      'no client config mentions liso yet: `liso mcp setup --client <name>`',
    );
  }
  final failed = checks.any((x) => x['status'] == 'fail');
  c.out.result({'ok': !failed, 'checks': checks}, () {
    for (final x in checks) {
      final tag = switch (x['status']) {
        'ok' => '[ok]  ',
        'warn' => '[warn]',
        'fail' => '[FAIL]',
        _ => '[info]',
      };
      c.out.say(
        '$tag ${x['check']}: ${sanitizeText('${x['message']}', max: 400)}',
      );
    }
  });
  return failed ? ExitCodes.error : 0;
}

/// `liso mcp doctor`: remote approval status (server support, approver devices, profile scope).
Future<void> _remoteDoctor(
  CliContext ctx,
  Liso l,
  McpProfile profile,
  void Function(String name, String status, String message) add,
) async {
  const check = 'remote-approval';
  final scope = profile.remoteApprove;
  if (!l.hasAccount) return;
  if (scope == RemoteApproveScope.none) {
    add(
      check,
      'info',
      'off for profile "${profile.name}" (local approvers only); turn it on with '
          '`liso mcp profile set ${profile.name} --remote-approve writes`',
    );
    return;
  }
  if (l.isLocalOnly && ctx.overrides.approvals == null) {
    add(
      check,
      'info',
      'profile "${profile.name}" allows ${scope.wire}, but this account is local-only (no sync server)',
    );
    return;
  }
  final svc = approvalServiceFor(ctx.overrides, l);
  if (svc == null) {
    add(
      check,
      'info',
      'profile "${profile.name}" allows ${scope.wire}; pass the agent token to check the server and approver devices',
    );
    return;
  }
  bool supported;
  try {
    supported = await svc.serverSupportsAgentApprovals();
  } on Object {
    add(
      check,
      'warn',
      'could not reach the sync server to check remote approval support',
    );
    return;
  }
  if (!supported) {
    add(
      check,
      'warn',
      'the sync server does not relay agent approvals (old server): local approvers only',
    );
    return;
  }
  final approvers = await svc.approverDevicesFresh(force: true);
  if (approvers.isEmpty) {
    add(
      check,
      'warn',
      'server supports it, but no device approves agent requests: turn on "Approve agent requests on '
          'this device" in a Liso app (Settings > Security > Agent approvals)',
    );
    return;
  }
  final names = <String, String>{};
  try {
    for (final d in await l.devices.list()) {
      names[d.info.deviceId] = d.displayName;
    }
  } on Object {
    // names are optional
  }
  final list = [for (final a in approvers) names[a.deviceId] ?? a.deviceId]
      .join(', ');
  add(
    check,
    'ok',
    'profile "${profile.name}" allows ${scope.wire}; approver devices: $list '
        '(test with `liso approvals test`)',
  );
}
