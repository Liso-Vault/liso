// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as hash;
import 'package:liso_contracts/liso_contracts.dart' show canonicalJson;

import '../config.dart' show restrictPermissions;

const String auditGenesis = '0000000000000000000000000000000000000000000000000000000000000000';

/// Append-only, hash-chained JSONL audit log of `liso mcp` activity. Entries never contain
/// secret values: only event names, tool names, ids, field names, decisions and approvers.
///
/// Each line is `{"v":1,"seq":n,"ts":ms,"prev":<hash of line n-1>,...,"hash":h}` where
/// `h = hex(SHA-256(canonical JSON of the entry without "hash"))` and the first `prev` is 64
/// zeros. Editing, removing or reordering a line breaks the chain ([verifyAuditLog]).
/// Writers take an exclusive file lock, so several `liso mcp` processes can share the file.
class AuditLog {
  AuditLog(this.path);

  final String path;

  /// Appends [event] (string, number, bool, null or lists/maps of those).
  void append(String event, Map<String, Object?> data) {
    final f = File(path);
    final created = !f.existsSync();
    if (created) f.parent.createSync(recursive: true);
    final raf = f.openSync(mode: FileMode.append);
    try {
      if (created) restrictPermissions(path);
      raf.lockSync(FileLock.blockingExclusive);
      final last = _lastLine(raf);
      var seq = 0;
      var prev = auditGenesis;
      if (last != null) {
        final j = jsonDecode(last) as Map<String, Object?>;
        seq = ((j['seq'] as num?)?.toInt() ?? -1) + 1;
        prev = j['hash'] as String? ?? auditGenesis;
      }
      final entry = <String, Object?>{
        'v': 1,
        'seq': seq,
        'ts': DateTime.now().millisecondsSinceEpoch,
        'prev': prev,
        'event': event,
        for (final e in data.entries)
          if (e.value != null) e.key: e.value,
      };
      entry['hash'] = entryHash(entry);
      raf.setPositionSync(raf.lengthSync());
      raf.writeStringSync('${jsonEncode(entry)}\n');
      raf.flushSync();
    } finally {
      try {
        raf.unlockSync();
      } on Object {
        // closing releases the lock
      }
      raf.closeSync();
    }
  }

  static String entryHash(Map<String, Object?> entry) {
    final copy = Map<String, Object?>.of(entry)..remove('hash');
    return hash.sha256.convert(utf8.encode(canonicalJson(copy))).toString();
  }

  static String? _lastLine(RandomAccessFile raf) {
    final len = raf.lengthSync();
    if (len == 0) return null;
    var start = len;
    final chunks = <List<int>>[];
    while (start > 0) {
      final n = start >= 4096 ? 4096 : start;
      start -= n;
      raf.setPositionSync(start);
      chunks.insert(0, raf.readSync(n));
      final all = chunks.expand((c) => c).toList();
      final text = utf8.decode(all, allowMalformed: true).trimRight();
      final i = text.lastIndexOf('\n');
      if (i >= 0) return text.substring(i + 1);
      if (start == 0) return text.isEmpty ? null : text;
    }
    return null;
  }
}

class AuditVerifyResult {
  AuditVerifyResult(this.entries, this.firstBadLine, this.problem);
  final int entries;

  /// 1-based line number of the first broken entry, or null when the chain is intact.
  final int? firstBadLine;
  final String? problem;
  bool get ok => firstBadLine == null;
}

/// Checks the whole chain.
AuditVerifyResult verifyAuditLog(String path) {
  final f = File(path);
  if (!f.existsSync()) return AuditVerifyResult(0, null, null);
  var prev = auditGenesis;
  var n = 0;
  final lines = f.readAsLinesSync();
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty) continue;
    Map<String, Object?> j;
    try {
      j = jsonDecode(line) as Map<String, Object?>;
    } on Object {
      return AuditVerifyResult(n, i + 1, 'not JSON');
    }
    if (j['seq'] != n) return AuditVerifyResult(n, i + 1, 'sequence gap');
    if (j['prev'] != prev) return AuditVerifyResult(n, i + 1, 'previous hash does not match');
    if (j['hash'] != AuditLog.entryHash(j)) return AuditVerifyResult(n, i + 1, 'entry hash does not match');
    prev = j['hash']! as String;
    n++;
  }
  return AuditVerifyResult(n, null, null);
}
