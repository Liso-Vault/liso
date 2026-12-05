// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_sdk/liso_sdk.dart';

/// Result of one in-process `liso` run.
class CliResult {
  CliResult(this.code, this.out, this.err);
  final int code;
  final String out;
  final String err;

  Object? get json => jsonDecode(out);
  Map<String, Object?> get map => json! as Map<String, Object?>;

  @override
  String toString() => 'exit $code\nstdout: $out\nstderr: $err';
}

/// A throwaway config directory with helpers to run commands in it.
class CliHome {
  CliHome._(this.dir);

  static Future<CliHome> create() async =>
      CliHome._((await Directory.systemTemp.createTemp('liso-cli-test-')).path);

  final String dir;
  String? session;
  final Map<String, String> env = {};

  Future<CliResult> run(
    List<String> args, {
    List<String>? input,
    Map<String, String> env = const {},
    bool withSession = true,
    CliOverrides? overrides,
  }) async {
    final io = BufferIo(
      input: input,
      env: {
        'LISO_CONFIG_DIR': dir,
        'LISO_APPROVAL_NATIVE': '0',
        ...this.env,
        if (withSession && session != null) 'LISO_SESSION': session!,
        ...env,
      },
    );
    final code = await runLiso(
      args,
      io: io,
      overrides: overrides ?? const CliOverrides(kdf: LisoKdfConfig.testing),
    );
    return CliResult(code, io.out.toString(), io.err.toString());
  }

  /// `liso init --local-only` (or with a server) and remembers the session.
  Future<Map<String, Object?>> init({String password = 'pw-1', List<String> extra = const ['--local-only']}) async {
    final r = await run(['--json', 'init', ...extra, '--passwordenv', 'PW'], env: {'PW': password});
    if (r.code != 0) throw StateError('init failed: $r');
    session = r.map['session']! as String;
    return r.map;
  }

  Future<void> dispose() async {
    try {
      await Directory(dir).delete(recursive: true);
    } on Object {
      // best effort
    }
  }
}

/// Repository root (walks up to `packs/core-vault`).
final String repoRoot = () {
  var dir = Directory.current.absolute;
  while (true) {
    if (Directory('${dir.path}/packs/core-vault').existsSync() &&
        Directory('${dir.path}/server/sync').existsSync()) {
      return dir.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) throw StateError('repo root not found');
    dir = parent;
  }
}();

/// An approver for tests that always answers the same way and counts calls.
class FakeApprover implements Approver {
  FakeApprover({this.approve = true, this.available = true, this.grant, this.trust});

  bool approve;
  bool available;
  Duration? grant;

  /// "Trust this agent" in the answer.
  Duration? trust;
  final List<ApprovalRequest> requests = [];

  @override
  String get id => 'fake';

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<ApprovalDecision> request(ApprovalRequest r) async {
    requests.add(r);
    return approve
        ? ApprovalDecision(approved: true, approver: id, grant: grant, trust: trust)
        : const ApprovalDecision.denied('fake');
  }
}

/// [BufferIo] whose input lines can arrive later (interactive flows such as QR pairing).
class QueueIo extends BufferIo {
  QueueIo({super.env});

  final List<String> _lines = [];
  Completer<void>? _waiting;

  void push(String line) {
    _lines.add(line);
    _waiting?.complete();
    _waiting = null;
  }

  @override
  Future<String?> readLine({bool hidden = false}) async {
    while (_lines.isEmpty) {
      await (_waiting ??= Completer<void>()).future;
    }
    return _lines.removeAt(0);
  }
}

/// Polls [read] until [pattern] matches, returning the first group (or the whole match).
Future<String> waitFor(String Function() read, RegExp pattern, {Duration timeout = const Duration(seconds: 60)}) async {
  final end = DateTime.now().add(timeout);
  while (true) {
    final m = pattern.firstMatch(read());
    if (m != null) return m.groupCount > 0 ? m.group(1)! : m.group(0)!;
    if (DateTime.now().isAfter(end)) throw TimeoutException('waiting for $pattern');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}
