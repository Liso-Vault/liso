// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../support.dart';

/// Runs the real sync server (`server/sync`) with `wrangler dev` on a random port and a
/// throwaway persistence directory. Secrets come from `server/sync/.dev.vars` and are never
/// printed.
class SyncServerHarness {
  SyncServerHarness._(this.process, this.url, this.setupCode, this._dir);

  final Process process;
  final Uri url;

  /// SETUP_CODE from .dev.vars (null when not set).
  final String? setupCode;
  final Directory _dir;
  final StringBuffer _log = StringBuffer();

  static String get serverDir => '$repoRoot/server/sync';
  static String get wranglerPath => '$serverDir/node_modules/.bin/wrangler';

  /// Null when the server can run here, else why not (the tests are skipped with it).
  static String? unavailableReason() {
    if (Platform.environment['LISO_SKIP_INTEGRATION'] == '1') {
      return 'LISO_SKIP_INTEGRATION=1';
    }
    if (!File(wranglerPath).existsSync()) {
      return 'wrangler not installed (run pnpm install in the repo root): $wranglerPath';
    }
    if (!File('$serverDir/.dev.vars').existsSync()) {
      return 'server/sync/.dev.vars missing (TOKEN_SECRET, SETUP_CODE)';
    }
    return null;
  }

  static String? _readVar(String name) {
    for (final line in File('$serverDir/.dev.vars').readAsLinesSync()) {
      final t = line.trim();
      if (t.startsWith('#') || !t.contains('=')) continue;
      final i = t.indexOf('=');
      if (t.substring(0, i).trim() != name) continue;
      var v = t.substring(i + 1).trim();
      if (v.length >= 2 &&
          ((v.startsWith('"') && v.endsWith('"')) ||
              (v.startsWith("'") && v.endsWith("'")))) {
        v = v.substring(1, v.length - 1);
      }
      return v;
    }
    return null;
  }

  static Future<int> _freePort() async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final p = s.port;
    await s.close();
    return p;
  }

  static Future<SyncServerHarness> start({
    Map<String, String> vars = const {},
    Duration timeout = const Duration(seconds: 120),
  }) async {
    // The probed port can be taken before wrangler binds it (workerd also binds extra
    // sockets), so a clash with another local server retries on a fresh port.
    for (var attempt = 1; ; attempt++) {
      try {
        return await _startOnce(vars: vars, timeout: timeout);
      } on _PortInUse {
        if (attempt >= 3) rethrow;
      }
    }
  }

  static Future<SyncServerHarness> _startOnce({
    Map<String, String> vars = const {},
    Duration timeout = const Duration(seconds: 120),
  }) async {
    final dir = await Directory.systemTemp.createTemp('liso-sync-it-');
    final env = {
      ...Platform.environment,
      'CI': '1',
      'WRANGLER_SEND_METRICS': 'false',
      'NO_COLOR': '1',
    };
    final mig = await Process.run(
      wranglerPath,
      ['d1', 'migrations', 'apply', 'DB', '--local', '--persist-to', dir.path],
      workingDirectory: serverDir,
      environment: env,
    );
    if (mig.exitCode != 0) {
      throw StateError('wrangler d1 migrations failed (exit ${mig.exitCode})');
    }
    final port = await _freePort();
    final p = await Process.start(
      wranglerPath,
      [
        'dev',
        '--port',
        '$port',
        '--ip',
        '127.0.0.1',
        '--persist-to',
        dir.path,
        '--show-interactive-dev-session=false',
        // Pin the defaults the tests expect, whatever a developer's .dev.vars says.
        for (final e in {'REGISTRATION_MODE': 'owner', ...vars}.entries) ...[
          '--var',
          '${e.key}:${e.value}',
        ],
      ],
      workingDirectory: serverDir,
      environment: env,
    );
    final h = SyncServerHarness._(
      p,
      Uri.parse('http://127.0.0.1:$port'),
      _readVar('SETUP_CODE'),
      dir,
    );
    // Keep a short log for failures (wrangler does not print .dev.vars values).
    p.stdout.transform(utf8.decoder).listen(h._append);
    p.stderr.transform(utf8.decoder).listen(h._append);
    final end = DateTime.now().add(timeout);
    final client = HttpClient();
    try {
      while (true) {
        if (h.recentLog.contains('Address already in use')) {
          final log = h.recentLog;
          await h.stop();
          throw _PortInUse(log);
        }
        if (DateTime.now().isAfter(end)) {
          await h.stop();
          throw StateError('sync server did not start in time\n${h.recentLog}');
        }
        try {
          final req = await client.getUrl(h.url.resolve('/v1/meta'));
          final res = await req.close();
          await res.drain<void>();
          if (res.statusCode == 200) break;
        } on Object {
          // not up yet
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    } finally {
      client.close(force: true);
    }
    return h;
  }

  void _append(String s) {
    _log.write(s);
    if (_log.length > 20000) {
      final t = _log.toString();
      _log
        ..clear()
        ..write(t.substring(t.length - 10000));
    }
  }

  String get recentLog => _log.toString();

  Future<void> stop() async {
    process.kill(ProcessSignal.sigint);
    try {
      await process.exitCode.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
    }
    try {
      await _dir.delete(recursive: true);
    } on Object {
      // best effort
    }
  }
}

class _PortInUse implements Exception {
  _PortInUse(this.log);

  final String log;

  @override
  String toString() => 'sync server port already in use\n$log';
}
