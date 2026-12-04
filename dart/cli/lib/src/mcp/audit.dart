// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:liso_contracts/liso_contracts.dart' show canonicalJson;
import 'package:path/path.dart' as p;

import '../config.dart' show restrictPermissions;

const String auditGenesis = '0000000000000000000000000000000000000000000000000000000000000000';

/// File name of the tail anchor next to the audit log (see [AuditLog]).
const String auditAnchorFileName = 'audit-anchor.json';

/// File name of the key that MACs the tail anchor (0600, like `approval-link.key`).
const String auditAnchorKeyFileName = 'audit-anchor.key';

/// Event written into the chain when [AuditLog.append] finds that the log no longer reaches the
/// anchored tail (truncated, rolled back or rewritten). [verifyAuditLog] fails on it.
const String auditAnchorMismatchEvent = 'audit_anchor_mismatch';

/// Event written when a non-empty log gets its first anchor (a log from before anchoring, or an
/// anchor that was deleted). Informational: it records how many entries existed unanchored.
const String auditAnchorCreatedEvent = 'audit_anchor_created';

/// Append-only, hash-chained JSONL audit log of `liso mcp` activity. Entries never contain
/// secret values: only event names, tool names, ids, field names, decisions and approvers.
///
/// Each line is `{"v":1,"seq":n,"ts":ms,"prev":<hash of line n-1>,...,"hash":h}` where
/// `h = hex(SHA-256(canonical JSON of the entry without "hash"))` and the first `prev` is 64
/// zeros. Editing, removing or reordering a line breaks the chain ([verifyAuditLog]).
/// Writers take an exclusive file lock, so several `liso mcp` processes can share the file.
///
/// The chain alone cannot show that lines were cut off the end or that the whole file was
/// replaced by an older copy. So every append also rewrites a tail anchor outside the log
/// ([anchorPath], `{"v":1,"seq":n,"hash":h,"mac":m}`, atomically through a temp file and a
/// rename) with `m = HMAC-SHA256(key, "liso-audit-anchor-v1:<seq>:<hash>")` under a random key in
/// [keyPath] (mode 0600; on Windows private to the user, like the desktop-app pairing key).
/// [verifyAuditLog] fails when the log's last entry is not the anchored one. Rolling back the log
/// and the anchor together, or forging an anchor with the key, still needs the same user's
/// access; a desktop-app or server anchor would close that.
class AuditLog {
  AuditLog(this.path, {String? anchorPath, String? keyPath})
    : anchorPath = anchorPath ?? p.join(p.dirname(path), auditAnchorFileName),
      keyPath = keyPath ?? p.join(p.dirname(path), auditAnchorKeyFileName);

  final String path;
  final String anchorPath;
  final String keyPath;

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
      final key = _loadOrCreateKey(keyPath);
      final anchor = readAuditAnchor(anchorPath);
      final tailSeq = seq - 1;
      if (anchor == null) {
        if (tailSeq >= 0) {
          (seq, prev) = _write(raf, seq, prev, auditAnchorCreatedEvent, {'unanchored_entries': seq});
        }
      } else {
        final reason = !anchor.verifies(key)
            ? 'bad_mac'
            : anchor.seq > tailSeq
            ? 'truncated'
            : anchor.seq == tailSeq && anchor.hash != prev
            ? 'rewritten'
            : null;
        if (reason != null) {
          (seq, prev) = _write(raf, seq, prev, auditAnchorMismatchEvent, {
            'reason': reason,
            'anchor_seq': anchor.seq,
            'anchor_hash': anchor.hash,
          });
        }
      }
      (seq, prev) = _write(raf, seq, prev, event, data);
      raf.flushSync();
      _writeAnchor(anchorPath, key, seq - 1, prev);
    } finally {
      try {
        raf.unlockSync();
      } on Object {
        // closing releases the lock
      }
      raf.closeSync();
    }
  }

  /// Writes one entry; returns the next seq and this entry's hash.
  static (int, String) _write(RandomAccessFile raf, int seq, String prev, String event, Map<String, Object?> data) {
    final entry = <String, Object?>{
      'v': 1,
      'seq': seq,
      'ts': DateTime.now().millisecondsSinceEpoch,
      'prev': prev,
      'event': event,
      for (final e in data.entries)
        if (e.value != null) e.key: e.value,
    };
    final h = entryHash(entry);
    entry['hash'] = h;
    raf.setPositionSync(raf.lengthSync());
    raf.writeStringSync('${jsonEncode(entry)}\n');
    return (seq + 1, h);
  }

  static String entryHash(Map<String, Object?> entry) {
    final copy = Map<String, Object?>.of(entry)..remove('hash');
    return crypto.sha256.convert(utf8.encode(canonicalJson(copy))).toString();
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

/// The tail anchor: the last entry's seq and hash, MACed under the anchor key.
class AuditAnchor {
  AuditAnchor(this.seq, this.hash, this.mac);
  final int seq;
  final String hash;
  final String mac;

  static String macFor(List<int> key, int seq, String h) =>
      crypto.Hmac(crypto.sha256, key).convert(utf8.encode('liso-audit-anchor-v1:$seq:$h')).toString();

  bool verifies(List<int>? key) {
    if (key == null) return false;
    final want = macFor(key, seq, hash);
    if (want.length != mac.length) return false;
    var d = 0;
    for (var i = 0; i < want.length; i++) {
      d |= want.codeUnitAt(i) ^ mac.codeUnitAt(i);
    }
    return d == 0;
  }
}

/// Reads the anchor file, or null when it is missing or malformed.
AuditAnchor? readAuditAnchor(String path) {
  try {
    final f = File(path);
    if (!f.existsSync()) return null;
    final j = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
    if (j['v'] != 1) return null;
    return AuditAnchor((j['seq']! as num).toInt(), j['hash']! as String, j['mac']! as String);
  } on Object {
    return null;
  }
}

Uint8List? _readKey(String path) {
  try {
    final f = File(path);
    if (!f.existsSync()) return null;
    final k = base64Url.decode(base64Url.normalize(f.readAsLinesSync().first.trim()));
    return k.length == 32 ? k : null;
  } on Object {
    return null;
  }
}

Uint8List _loadOrCreateKey(String path) {
  final existing = _readKey(path);
  if (existing != null) return existing;
  final rnd = Random.secure();
  final key = Uint8List.fromList([for (var i = 0; i < 32; i++) rnd.nextInt(256)]);
  _writeAtomic(path, '${base64Url.encode(key).replaceAll('=', '')}\n', private: true);
  return key;
}

void _writeAnchor(String path, List<int> key, int seq, String h) {
  final j = {'v': 1, 'seq': seq, 'hash': h, 'mac': AuditAnchor.macFor(key, seq, h)};
  _writeAtomic(path, '${jsonEncode(j)}\n');
}

/// Temp file, flush, rename. The anchor holds no secret, so only the key file is restricted.
void _writeAtomic(String path, String text, {bool private = false}) {
  final tmp = File('$path.tmp');
  if (tmp.existsSync()) tmp.deleteSync();
  tmp.parent.createSync(recursive: true);
  tmp.createSync();
  if (private) restrictPermissions(tmp.path);
  tmp.writeAsStringSync(text, flush: true);
  tmp.renameSync(path);
}

class AuditVerifyResult {
  AuditVerifyResult(this.entries, this.firstBadLine, this.problem, {this.anchored = false});
  final int entries;

  /// 1-based line number of the first broken entry (or of a recorded anchor mismatch), or null.
  final int? firstBadLine;

  /// Why the log does not verify, or null when the chain is intact and ends at the anchor.
  final String? problem;

  /// Whether the log's tail matched a valid anchor.
  final bool anchored;
  bool get ok => problem == null;
}

/// Checks the whole chain, then that its last entry is the anchored tail (so truncation, deletion
/// and rollback to an older copy are caught), and that no earlier mismatch was recorded.
AuditVerifyResult verifyAuditLog(String path, {String? anchorPath, String? keyPath}) {
  anchorPath ??= p.join(p.dirname(path), auditAnchorFileName);
  keyPath ??= p.join(p.dirname(path), auditAnchorKeyFileName);
  final f = File(path);
  final lines = <String>[];
  if (f.existsSync()) {
    // a shared lock waits out an append that has written its line but not yet its anchor
    final raf = f.openSync();
    try {
      try {
        raf.lockSync(FileLock.blockingShared);
      } on Object {
        // best effort
      }
      final bytes = raf.readSync(raf.lengthSync());
      lines.addAll(const LineSplitter().convert(utf8.decode(bytes, allowMalformed: true)));
    } finally {
      raf.closeSync();
    }
  }
  var prev = auditGenesis;
  var n = 0;
  int? mismatchLine;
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
    if (j['event'] == auditAnchorMismatchEvent) mismatchLine ??= i + 1;
    prev = j['hash']! as String;
    n++;
  }
  final anchor = readAuditAnchor(anchorPath);
  if (anchor == null) {
    if (n == 0 && !File(anchorPath).existsSync()) return AuditVerifyResult(0, null, null);
    return AuditVerifyResult(
      n,
      null,
      File(anchorPath).existsSync()
          ? 'tail anchor is malformed'
          : 'tail anchor is missing (deleted, or the log predates anchoring)',
    );
  }
  if (!anchor.verifies(_readKey(keyPath))) return AuditVerifyResult(n, null, 'tail anchor MAC does not verify');
  final tail = n - 1;
  if (anchor.seq > tail) {
    return AuditVerifyResult(
      n,
      null,
      'log truncated or rolled back: the anchor is at entry ${anchor.seq + 1} but the log has $n entries',
    );
  }
  if (anchor.seq < tail) {
    return AuditVerifyResult(
      n,
      null,
      '${tail - anchor.seq} entries after the anchored tail (written without updating the anchor, or an interrupted append)',
    );
  }
  if (anchor.hash != prev) {
    return AuditVerifyResult(n, null, 'log rewritten: the last entry is not the anchored one');
  }
  if (mismatchLine != null) {
    return AuditVerifyResult(
      n,
      mismatchLine,
      'the log was truncated, rolled back or rewritten earlier (recorded at line $mismatchLine)',
      anchored: true,
    );
  }
  return AuditVerifyResult(n, null, null, anchored: true);
}
