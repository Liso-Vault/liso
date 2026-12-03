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
    // truncating the tail cannot be detected by the chain alone, but the rest still verifies
    File(path).writeAsStringSync('${lines.take(2).join('\n')}\n');
    expect(verifyAuditLog(path).ok, isTrue);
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
}
