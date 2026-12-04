// SPDX-License-Identifier: AGPL-3.0-only
// Starts the open sync server (`../server/sync`) with `wrangler dev` on a free port and a
// throwaway persistence directory. Secrets come from `server/sync/.dev.vars` and are never printed.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

class SyncServer {
  SyncServer._(this._process, this.url, this.setupCode, this._dir);

  final Process _process;
  final Uri url;
  final String? setupCode;
  final Directory _dir;
  final StringBuffer _log = StringBuffer();

  static String get _serverDir =>
      '${Directory.current.parent.path}/server/sync';
  static String get _wrangler => '$_serverDir/node_modules/.bin/wrangler';

  /// Null when the server can run here, else the skip reason.
  static String? unavailableReason() {
    if (Platform.environment['LISO_SKIP_INTEGRATION'] == '1') {
      return 'LISO_SKIP_INTEGRATION=1';
    }
    if (!File(_wrangler).existsSync()) {
      return 'wrangler not installed (pnpm install): $_wrangler';
    }
    if (!File('$_serverDir/.dev.vars').existsSync()) {
      return 'server/sync/.dev.vars missing';
    }
    return null;
  }

  static String? _var(String name) {
    for (final line in File('$_serverDir/.dev.vars').readAsLinesSync()) {
      final t = line.trim();
      final i = t.indexOf('=');
      if (t.startsWith('#') || i < 0 || t.substring(0, i).trim() != name) {
        continue;
      }
      var v = t.substring(i + 1).trim();
      if (v.length >= 2 && (v[0] == '"' || v[0] == "'") && v.endsWith(v[0])) {
        v = v.substring(1, v.length - 1);
      }
      return v;
    }
    return null;
  }

  static Future<SyncServer> start({
    Duration timeout = const Duration(seconds: 120),
  }) async {
    // The probed port can be taken before wrangler binds it (workerd also binds extra
    // sockets), so a clash with another local server retries on a fresh port.
    for (var attempt = 1; ; attempt++) {
      try {
        return await _startOnce(timeout: timeout);
      } on _PortInUse {
        if (attempt >= 3) rethrow;
      }
    }
  }

  static Future<SyncServer> _startOnce({
    Duration timeout = const Duration(seconds: 120),
  }) async {
    final dir = await Directory.systemTemp.createTemp('liso-client-sync-');
    final env = {
      ...Platform.environment,
      'CI': '1',
      'WRANGLER_SEND_METRICS': 'false',
      'NO_COLOR': '1',
    };
    final mig = await Process.run(
      _wrangler,
      ['d1', 'migrations', 'apply', 'DB', '--local', '--persist-to', dir.path],
      workingDirectory: _serverDir,
      environment: env,
    );
    if (mig.exitCode != 0) {
      throw StateError('wrangler d1 migrations failed (exit ${mig.exitCode})');
    }
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    final p = await Process.start(
      _wrangler,
      [
        'dev',
        '--port',
        '$port',
        '--ip',
        '127.0.0.1',
        '--persist-to',
        dir.path,
        '--show-interactive-dev-session=false',
      ],
      workingDirectory: _serverDir,
      environment: env,
    );
    final s = SyncServer._(
      p,
      Uri.parse('http://127.0.0.1:$port'),
      _var('SETUP_CODE'),
      dir,
    );
    p.stdout.transform(utf8.decoder).listen(s._append);
    p.stderr.transform(utf8.decoder).listen(s._append);
    final end = DateTime.now().add(timeout);
    final client = HttpClient();
    try {
      while (true) {
        if (s.recentLog.contains('Address already in use')) {
          final log = s.recentLog;
          await s.stop();
          throw _PortInUse(log);
        }
        if (DateTime.now().isAfter(end)) {
          await s.stop();
          throw StateError('sync server did not start in time\n${s.recentLog}');
        }
        try {
          final res = await (await client.getUrl(s.url.resolve('/v1/meta')))
              .close();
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
    return s;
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
    _process.kill(ProcessSignal.sigint);
    try {
      await _process.exitCode.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      _process.kill(ProcessSignal.sigkill);
    }
    try {
      await _dir.delete(recursive: true);
    } on Object {
      // best effort
    }
  }
}

Future<void> eventually(
  bool Function() cond, {
  Duration timeout = const Duration(seconds: 20),
  String? reason,
}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) {
      throw StateError(
        'timed out waiting${reason == null ? '' : ' for $reason'}',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

class _PortInUse implements Exception {
  _PortInUse(this.log);

  final String log;

  @override
  String toString() => 'sync server port already in use\n$log';
}
