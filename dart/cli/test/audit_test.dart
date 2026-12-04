// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:liso_cli/liso_cli.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late String path;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('liso-audit-');
    path = '${dir.path}/audit.jsonl';
  });
  tearDown(() => dir.delete(recursive: true));

  test('entries chain and verify', () {
    final log = AuditLog(path);
    for (var i = 0; i < 5; i++) {
      log.append('tool_call', {'tool': 'get_secret', 'n': i, 'skip': null});
    }
    final lines = File(path).readAsLinesSync();
    expect(lines, hasLength(5));
    final first = jsonDecode(lines.first) as Map<String, Object?>;
    expect(first['seq'], 0);
    expect(first['prev'], auditGenesis);
    expect(first.containsKey('skip'), isFalse);
    final second = jsonDecode(lines[1]) as Map<String, Object?>;
    expect(second['prev'], first['hash']);
    final r = verifyAuditLog(path);
    expect(r.ok, isTrue);
    expect(r.entries, 5);
    if (!Platform.isWindows) expect(File(path).statSync().mode & 0x1ff, 0x180);
  });

  test('editing a line breaks the chain', () {
    final log = AuditLog(path);
    for (var i = 0; i < 4; i++) {
      log.append('tool_call', {'outcome': 'denied'});
    }
    final lines = File(path).readAsLinesSync();
    lines[2] = lines[2].replaceFirst('denied', 'ok');
    File(path).writeAsStringSync('${lines.join('\n')}\n');
    final r = verifyAuditLog(path);
    expect(r.ok, isFalse);
    expect(r.firstBadLine, 3);
  });

  test('removing or reordering lines breaks the chain', () {
    final log = AuditLog(path);
    for (var i = 0; i < 4; i++) {
      log.append('e', {'i': i});
    }
    final lines = File(path).readAsLinesSync();
    File(path).writeAsStringSync('${[lines[0], lines[2], lines[3]].join('\n')}\n');
    expect(verifyAuditLog(path).firstBadLine, 2);
    File(path).writeAsStringSync('${[lines[1], lines[0]].join('\n')}\n');
    expect(verifyAuditLog(path).ok, isFalse);
    // truncating the tail keeps a valid chain; the anchor catches it
    File(path).writeAsStringSync('${lines.take(2).join('\n')}\n');
    final t = verifyAuditLog(path);
    expect(t.ok, isFalse);
    expect(t.problem, contains('truncated'));
  });

  test('a rewritten line with a recomputed hash still breaks the next link', () {
    final log = AuditLog(path);
    for (var i = 0; i < 3; i++) {
      log.append('e', {'i': i});
    }
    final lines = File(path).readAsLinesSync();
    final e = jsonDecode(lines[1]) as Map<String, Object?>;
    e['i'] = 99;
    e['hash'] = AuditLog.entryHash(e);
    lines[1] = jsonEncode(e);
    File(path).writeAsStringSync('${lines.join('\n')}\n');
    expect(verifyAuditLog(path).firstBadLine, 3);
  });

  test('missing file verifies as empty; CLI verify command', () async {
    expect(verifyAuditLog(path).entries, 0);
    AuditLog(path).append('server_start', {});
    final io = BufferIo(env: {'LISO_CONFIG_DIR': dir.path});
    expect(await runLiso(['--json', 'mcp', 'audit', 'verify'], io: io), 0);
    expect((jsonDecode(io.out.toString()) as Map)['entries'], 1);
  });

  group('tail anchor', () {
    String anchorPath() => '${dir.path}/$auditAnchorFileName';
    String keyPath() => '${dir.path}/$auditAnchorKeyFileName';
    List<String> events() => [
      for (final l in File(path).readAsLinesSync()) (jsonDecode(l) as Map<String, Object?>)['event']! as String,
    ];

    test('append writes a MACed anchor at the tail and a private key', () {
      final log = AuditLog(path);
      for (var i = 0; i < 3; i++) {
        log.append('e', {'i': i});
      }
      final last = jsonDecode(File(path).readAsLinesSync().last) as Map<String, Object?>;
      final a = readAuditAnchor(anchorPath())!;
      expect(a.seq, 2);
      expect(a.hash, last['hash']);
      expect(File('${anchorPath()}.tmp').existsSync(), isFalse);
      if (!Platform.isWindows) expect(File(keyPath()).statSync().mode & 0x1ff, 0x180);
      final r = verifyAuditLog(path);
      expect(r.ok, isTrue, reason: r.problem);
      expect(r.anchored, isTrue);
      expect(events(), ['e', 'e', 'e']);
    });

    test('deleting the whole log is reported', () {
      AuditLog(path).append('e', {});
      File(path).deleteSync();
      final r = verifyAuditLog(path);
      expect(r.ok, isFalse);
      expect(r.problem, contains('truncated'));
    });

    test('rolling back to an older copy of the log is reported', () {
      final log = AuditLog(path);
      log.append('e', {'i': 0});
      final old = File(path).readAsStringSync();
      log.append('e', {'i': 1});
      log.append('e', {'i': 2});
      File(path).writeAsStringSync(old);
      expect(verifyAuditLog(path).problem, contains('truncated'));
    });

    test('a same-length rewrite with a recomputed chain is reported', () {
      final log = AuditLog(path);
      for (var i = 0; i < 2; i++) {
        log.append('e', {'outcome': 'denied'});
      }
      // rebuild a different chain of the same length from scratch
      final other = '${dir.path}/other/audit.jsonl';
      final o = AuditLog(other);
      for (var i = 0; i < 2; i++) {
        o.append('e', {'outcome': 'ok'});
      }
      File(path).writeAsStringSync(File(other).readAsStringSync());
      final r = verifyAuditLog(path);
      expect(r.ok, isFalse);
      expect(r.problem, contains('rewritten'));
    });

    test('a forged or keyless anchor does not verify', () {
      final log = AuditLog(path);
      log.append('e', {});
      log.append('e', {});
      final lines = File(path).readAsLinesSync();
      File(path).writeAsStringSync('${lines.first}\n');
      final first = jsonDecode(lines.first) as Map<String, Object?>;
      // attacker rewrites the anchor without the key
      File(anchorPath()).writeAsStringSync(jsonEncode({'v': 1, 'seq': 0, 'hash': first['hash'], 'mac': 'ab' * 32}));
      expect(verifyAuditLog(path).problem, contains('MAC'));
      File(keyPath()).deleteSync();
      expect(verifyAuditLog(path).ok, isFalse);
    });

    test('deleting the anchor is reported', () {
      AuditLog(path).append('e', {});
      File(anchorPath()).deleteSync();
      expect(verifyAuditLog(path).problem, contains('missing'));
    });

    test('appending after a truncation records the mismatch in the chain', () {
      final log = AuditLog(path);
      for (var i = 0; i < 4; i++) {
        log.append('e', {'i': i});
      }
      final lines = File(path).readAsLinesSync();
      File(path).writeAsStringSync('${lines.take(2).join('\n')}\n');
      log.append('after', {});
      expect(events(), ['e', 'e', auditAnchorMismatchEvent, 'after']);
      final m = jsonDecode(File(path).readAsLinesSync()[2]) as Map<String, Object?>;
      expect(m['reason'], 'truncated');
      expect(m['anchor_seq'], 3);
      final r = verifyAuditLog(path);
      expect(r.ok, isFalse);
      expect(r.firstBadLine, 3);
      expect(r.anchored, isTrue);
    });

    test('an interrupted append (anchor one behind) is reported, then healed by the next append', () {
      final log = AuditLog(path);
      log.append('e', {});
      final anchor = File(anchorPath()).readAsStringSync();
      log.append('e', {});
      File(anchorPath()).writeAsStringSync(anchor);
      expect(verifyAuditLog(path).problem, contains('after the anchored tail'));
      log.append('e', {});
      expect(verifyAuditLog(path).ok, isTrue);
      expect(events(), ['e', 'e', 'e']);
    });

    test('a log from before anchoring gets anchored on the next append', () {
      final log = AuditLog(path);
      log.append('e', {});
      log.append('e', {});
      File(anchorPath()).deleteSync();
      File(keyPath()).deleteSync();
      expect(verifyAuditLog(path).ok, isFalse);
      log.append('next', {});
      expect(events(), ['e', 'e', auditAnchorCreatedEvent, 'next']);
      expect(verifyAuditLog(path).ok, isTrue);
    });

    test('CLI verify reports truncation', () async {
      final log = AuditLog(path);
      log.append('server_start', {});
      log.append('server_stop', {});
      final lines = File(path).readAsLinesSync();
      File(path).writeAsStringSync('${lines.first}\n');
      final io = BufferIo(env: {'LISO_CONFIG_DIR': dir.path});
      expect(await runLiso(['--json', 'mcp', 'audit', 'verify'], io: io), isNot(0));
      final j = jsonDecode(io.out.toString()) as Map<String, Object?>;
      expect(j['ok'], isFalse);
      expect(j['problem'], contains('truncated'));
      final human = BufferIo(env: {'LISO_CONFIG_DIR': dir.path});
      await runLiso(['mcp', 'audit', 'verify'], io: human);
      expect(human.out.toString(), contains('BROKEN: log truncated'));
    });
  });
}
