// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../command.dart';
import '../config.dart';
import '../mcp/approval.dart';
import '../output.dart';
import '../session.dart';
import '../windows.dart' show windowsPathTrusted;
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
      await ctx.unlocked(); // fail before saving if the session is bad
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
    final (_, t) = await ctx.issueAgentToken(prof, ttl);
    token = t;
    env['LISO_AGENT_TOKEN'] = t;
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
