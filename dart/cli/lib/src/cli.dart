// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';

import 'command.dart';
import 'commands/account.dart';
import 'commands/account_move.dart';
import 'commands/approvals.dart';
import 'commands/device.dart';
import 'commands/items.dart';
import 'commands/files.dart';
import 'commands/mcp.dart';
import 'commands/native_host.dart';
import 'commands/sends_and_signing.dart';
import 'commands/serve.dart';
import 'commands/ssh_agent.dart';
import 'commands/vault.dart';
import 'commands/tools.dart';
import 'config.dart';
import 'context.dart';
import 'io.dart';
import 'output.dart';
import 'version.dart';

class _Runner extends LisoRunnerBase {
  _Runner(this.io, this.overrides)
    : super('liso', 'Liso command-line client and MCP server.\n\n'
          'Sessions: `liso unlock` prints a key; export it as LISO_SESSION.') {
    argParser
      ..addFlag('json', negatable: false, help: 'Machine-readable JSON output.')
      ..addFlag('raw', negatable: false, help: 'Only the value (single-value commands) or compact JSON; no messages.')
      ..addFlag('pretty', negatable: false, help: 'Indent JSON output.')
      ..addFlag('quiet', abbr: 'q', negatable: false, help: 'Only print results.')
      ..addFlag('nointeraction', negatable: false, help: 'Never prompt (fail instead).')
      ..addOption('session', help: 'Session key, or `-` to read it from stdin (default: \$LISO_SESSION). '
          'A key given here is visible in the process list; prefer LISO_SESSION or --session-file.')
      ..addOption('session-file', help: 'Read the session key from the first line of this file.', valueHelp: 'PATH')
      ..addOption('config-dir', help: 'State directory (default: \$LISO_CONFIG_DIR or the platform config dir).')
      ..addFlag('version', negatable: false, help: 'Print the version.');
    for (final c in [
      InitCommand(),
      LoginCommand(),
      LogoutCommand(),
      UnlockCommand(),
      LockCommand(),
      SyncCommand(),
      StatusCommand(),
      ConfigCommand(),
      AccountCommand(),
      ListCommand(),
      GetCommand(),
      CreateCommand(),
      EditCommand(),
      DeleteCommand(),
      RestoreCommand(),
      MoveCommand(),
      FileCommand(),
      VaultCommand(),
      EncodeCommand(),
      InjectCommand(),
      GenerateCommand(),
      ExportCommand(),
      ImportCommand(),
      PackCommand(),
      RunCommand(),
      DeviceCommand(),
      McpCommand(),
      ApprovalsCommand(),
      NativeHostCommand(),
      ServeCommand(),
      SshAgentCommand(),
      SendCommand(),
      SignCommand(),
      VerifyCommand(),
      CxfCommand(),
    ]) {
      addCommand(c);
    }
  }

  final CliIo io;
  final CliOverrides overrides;
  CliContext? _ctx;

  @override
  CliContext get ctx => _ctx ??= CliContext(io: io, configDir: defaultConfigDir(io.env), overrides: overrides);

  @override
  void printUsage() => io.out.writeln(usage);

  /// `--session KEY` (warns: argv is visible to other local users), `--session -` (stdin) or
  /// `--session-file PATH`.
  Future<String?> _sessionArg(ArgResults top) async {
    final s = top['session'] as String?;
    final file = top['session-file'] as String?;
    if (s != null && file != null) throw UsageException('use --session or --session-file, not both', usage);
    if (file != null) {
      final f = File(file);
      if (!f.existsSync()) throw UsageException('session file not found', usage);
      final lines = f.readAsLinesSync();
      return lines.isEmpty ? '' : lines.first.trim();
    }
    if (s == '-') return utf8.decode(await io.readAllStdin()).trim();
    if (s != null) {
      io.err.writeln('warning: --session puts the session key in the process list where other '
          'local users can read it; use LISO_SESSION, --session-file or --session - instead');
    }
    return s;
  }

  @override
  Future<int?> runCommand(ArgResults top) async {
    final sessionArg = await _sessionArg(top);
    _ctx = CliContext(
      io: io,
      configDir: (top['config-dir'] as String?) ?? defaultConfigDir(io.env),
      json: top['json'] as bool,
      quiet: top['quiet'] as bool,
      noInteraction: top['nointeraction'] as bool,
      raw: top['raw'] as bool,
      pretty: top['pretty'] as bool,
      sessionArg: sessionArg,
      overrides: overrides,
    );
    if (top['version'] == true) {
      io.out.writeln(lisoCliVersionLine);
      return 0;
    }
    return super.runCommand(top);
  }
}

/// Runs the CLI and returns the exit code (never calls `exit`).
Future<int> runLiso(List<String> args, {CliIo? io, CliOverrides overrides = const CliOverrides()}) async {
  final cio = io ?? StdIo();
  final runner = _Runner(cio, overrides);
  final wantsJson = args.contains('--json');
  try {
    return await runner.run(args) ?? 0;
  } on UsageException catch (e) {
    if (wantsJson) {
      cio.out.writeln(jsonEncode({'error': {'exit_code': ExitCodes.usage, 'message': e.message}}));
    } else {
      cio.err
        ..writeln('error: ${e.message}')
        ..writeln()
        ..writeln(e.usage);
    }
    return ExitCodes.usage;
  } on Object catch (e) {
    final c = mapError(e, debug: cio.env['LISO_DEBUG'] == '1');
    if (wantsJson) {
      cio.out.writeln(jsonEncode({
        'error': {'exit_code': c.exitCode, 'message': c.message, 'details': ?c.details},
      }));
    } else {
      cio.err.writeln('error: ${c.message}');
      final d = c.details;
      if (d is List) {
        for (final x in d) {
          cio.err.writeln('  ${x is Map ? '${x['id']}  ${sanitizeText('${x['title'] ?? ''}')}' : x}');
        }
      }
    }
    return c.exitCode;
  } finally {
    await runner._ctx?.close();
  }
}
