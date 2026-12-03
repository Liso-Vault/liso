import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/api.dart' show KeyParameter;
import 'package:pointycastle/block/aes.dart';

import '../errors.dart';

/// A decoded custom Hive object written by a hive_generator style adapter:
/// one byte field count, then `(field index byte, value)` pairs.
///
/// [typeId] is the *user* type ID (the one in `@HiveType(typeId: …)`).
class HiveRecord {
  const HiveRecord(this.typeId, this.fields);

  final int typeId;
  final Map<int, Object?> fields;

  @override
  String toString() => 'HiveRecord(typeId: $typeId, fields: ${fields.keys})';
}

/// A `HiveList` reference (box name + keys). v1 never stored one.
class HiveListRef {
  const HiveListRef(this.boxName, this.keys);

  final String boxName;
  final List<Object> keys;
}

/// A frame that could not be decoded. Never fatal.
class HiveUnreadableEntry {
  const HiveUnreadableEntry({
    required this.boxName,
    required this.offset,
    required this.reason,
    this.key,
    this.typeId,
  });

  final String boxName;

  /// Byte offset of the frame in the box file.
  final int offset;

  /// Hive key of the entry, when the frame header was readable.
  final Object? key;

  /// User type ID of the top-level value, when known.
  final int? typeId;

  final String reason;

  @override
  String toString() =>
      'HiveUnreadableEntry($boxName@$offset key=$key typeId=$typeId: $reason)';
}

/// The live state of a box after replaying all frames (last write wins,
/// deletions applied), in Hive's key order (ints ascending, then strings).
class HiveBoxSnapshot {
  const HiveBoxSnapshot({
    required this.boxName,
    required this.entries,
    required this.unreadable,
    required this.frameCount,
    this.corruptTailOffset,
  });

  final String boxName;
  final Map<Object, Object?> entries;
  final List<HiveUnreadableEntry> unreadable;

  /// Number of frames that passed the CRC check.
  final int frameCount;

  /// If set, frames from this offset on failed their CRC and were ignored.
  /// (hive_ce would have truncated the file here.)
  final int? corruptTailOffset;
}

/// Read-only parser for hive_ce 2.x `.hive` box files, with optional
/// `HiveAesCipher` (AES-256-CBC per frame, random IV prefix, PKCS7, CRC32
/// seeded with crc32(sha256(key))) semantics.
///
/// Works on bytes only: it never opens, locks, compacts or writes a file.
class HiveReader {
  HiveReader._();

  /// Parses [bytes] of a box named [boxName]. Pass [key] for encrypted boxes.
  ///
  /// Throws [LegacyWrongKeyException] if the file is non-empty and its first
  /// frame fails the CRC under [key] (wrong key or not a box).
  static HiveBoxSnapshot parse(
    Uint8List bytes, {
    required String boxName,
    Uint8List? key,
  }) {
    final cipher = key == null ? null : _HiveAesCbc(key);
    final keyCrc = cipher?.keyCrc ?? 0;
    final state = <Object, Object?>{};
    final unreadableByKey = <Object, HiveUnreadableEntry>{};
    final unreadableNoKey = <HiveUnreadableEntry>[];
    var offset = 0;
    var frames = 0;
    int? corruptTail;

    while (offset < bytes.length) {
      if (bytes.length - offset < 4) {
        corruptTail = offset;
        break;
      }
      final frameLength = _u32(bytes, offset);
      if (frameLength < 8 || offset + frameLength > bytes.length) {
        corruptTail = offset;
        break;
      }
      final storedCrc = _u32(bytes, offset + frameLength - 4);
      final crcOk = Crc32.compute(bytes,
                  offset: offset, length: frameLength - 4, crc: keyCrc) ==
              storedCrc ||
          // hive_ce also accepts frames written without the key CRC.
          (keyCrc != 0 &&
              Crc32.compute(bytes, offset: offset, length: frameLength - 4) ==
                  storedCrc);
      if (!crcOk) {
        if (frames == 0) {
          throw LegacyWrongKeyException(
              'Box "$boxName": first frame failed its CRC (wrong key or not a Hive box)');
        }
        corruptTail = offset;
        break;
      }
      frames++;

      final body = _Reader(bytes, offset + 4, offset + frameLength - 4);
      Object? frameKey;
      try {
        frameKey = body.readKey();
        if (body.available == 0) {
          state.remove(frameKey);
          unreadableByKey.remove(frameKey);
        } else {
          final Uint8List plain;
          if (cipher != null) {
            plain = cipher.decrypt(body.readBytes(body.available));
          } else {
            plain = body.readBytes(body.available);
          }
          final valueReader = _Reader(plain, 0, plain.length);
          final value = valueReader.read();
          final top = value is HiveRecord ? value.typeId : null;
          state[frameKey] = value;
          unreadableByKey.remove(frameKey);
          if (top != null && valueReader.available != 0) {
            throw _FrameError('Trailing bytes after value', top);
          }
        }
      } on _FrameError catch (e) {
        final entry = HiveUnreadableEntry(
          boxName: boxName,
          offset: offset,
          key: frameKey,
          typeId: e.typeId,
          reason: e.message,
        );
        if (frameKey != null) {
          state.remove(frameKey);
          unreadableByKey[frameKey] = entry;
        } else {
          unreadableNoKey.add(entry);
        }
      }
      offset += frameLength;
    }

    if (frames == 0 && corruptTail != null) {
      throw LegacyWrongKeyException(
          'Box "$boxName": no readable frame (wrong key or not a Hive box)');
    }
    final keys = state.keys.toList()..sort(_compareKeys);
    return HiveBoxSnapshot(
      boxName: boxName,
      entries: {for (final k in keys) k: state[k]},
      unreadable: [...unreadableNoKey, ...unreadableByKey.values],
      frameCount: frames,
      corruptTailOffset: corruptTail,
    );
  }

  static int _compareKeys(Object a, Object b) {
    if (a is int) return b is int ? a.compareTo(b) : -1;
    if (b is int) return 1;
    return (a as String).compareTo(b as String);
  }
}

int _u32(Uint8List b, int o) =>
    b[o] | b[o + 1] << 8 | b[o + 2] << 16 | b[o + 3] << 24;

class _FrameError implements Exception {
  _FrameError(this.message, [this.typeId]);

  final String message;
  final int? typeId;
}

// Hive internal value type IDs (hive_ce FrameValueType).
const _nullT = 0,
    _intT = 1,
    _doubleT = 2,
    _boolT = 3,
    _stringT = 4,
    _byteListT = 5,
    _intListT = 6,
    _doubleListT = 7,
    _boolListT = 8,
    _stringListT = 9,
    _listT = 10,
    _mapT = 11,
    _hiveListT = 12,
    _intSetT = 13,
    _doubleSetT = 14,
    _stringSetT = 15,
    _dateTimeT = 16,
    _bigIntT = 17,
    _dateTimeTzT = 18,
    _setT = 19,
    _durationT = 20,
    _typeIdExtension = 21;

const _reservedTypeIds = 32;
const _reservedExtendedTypeIds = 64;

class _Reader {
  _Reader(this._b, this._o, this._limit)
      : _bd = ByteData.sublistView(_b);

  final Uint8List _b;
  final ByteData _bd;
  int _o;
  final int _limit;
  int _depth = 0;

  int get available => _limit - _o;

  void _need(int n) {
    if (n < 0 || _o + n > _limit) throw _FrameError('Unexpected end of frame');
  }

  int readByte() {
    _need(1);
    return _b[_o++];
  }

  int readWord() {
    _need(2);
    return _b[_o++] | _b[_o++] << 8;
  }

  int readUint32() {
    _need(4);
    final v = _u32(_b, _o);
    _o += 4;
    return v;
  }

  double readDouble() {
    _need(8);
    final v = _bd.getFloat64(_o, Endian.little);
    _o += 8;
    return v;
  }

  int readInt() {
    final d = readDouble();
    if (d.isNaN || d.isInfinite) throw _FrameError('Invalid int');
    return d.toInt();
  }

  Uint8List readBytes(int n) {
    _need(n);
    final v = Uint8List.fromList(_b.sublist(_o, _o + n));
    _o += n;
    return v;
  }

  String readString([int? n]) {
    final len = n ?? readUint32();
    _need(len);
    try {
      final s = utf8.decode(Uint8List.sublistView(_b, _o, _o + len));
      _o += len;
      return s;
    } on FormatException {
      throw _FrameError('Invalid UTF-8 string');
    }
  }

  Object readKey() {
    final t = readByte();
    if (t == 0) return readUint32();
    if (t == 1) return readString(readByte());
    throw _FrameError('Unsupported key type $t');
  }

  int _count() {
    final n = readUint32();
    // Every element takes at least one byte; reject absurd counts early.
    if (n > available) throw _FrameError('Collection length exceeds frame');
    return n;
  }

  Object? read() {
    if (++_depth > 64) throw _FrameError('Nesting too deep');
    try {
      var t = readByte();
      if (t == _typeIdExtension) t = readWord();
      switch (t) {
        case _nullT:
          return null;
        case _intT:
          return readInt();
        case _doubleT:
          return readDouble();
        case _boolT:
          return readByte() > 0;
        case _stringT:
          return readString();
        case _byteListT:
          return readBytes(readUint32());
        case _intListT:
        case _intSetT:
          final n = readUint32();
          _need(n * 8);
          final l = [for (var i = 0; i < n; i++) readInt()];
          return t == _intSetT ? l.toSet() : l;
        case _doubleListT:
        case _doubleSetT:
          final n = readUint32();
          _need(n * 8);
          final l = [for (var i = 0; i < n; i++) readDouble()];
          return t == _doubleSetT ? l.toSet() : l;
        case _boolListT:
          final n = readUint32();
          _need(n);
          return [for (var i = 0; i < n; i++) readByte() > 0];
        case _stringListT:
        case _stringSetT:
          final n = _count();
          final l = [for (var i = 0; i < n; i++) readString()];
          return t == _stringSetT ? l.toSet() : l;
        case _listT:
        case _setT:
          final n = _count();
          final l = [for (var i = 0; i < n; i++) read()];
          return t == _setT ? l.toSet() : l;
        case _mapT:
          final n = _count();
          final m = <Object?, Object?>{};
          for (var i = 0; i < n; i++) {
            final k = read();
            m[k] = read();
          }
          return m;
        case _hiveListT:
          final n = _count();
          final name = String.fromCharCodes(readBytes(readByte()));
          return HiveListRef(name, [for (var i = 0; i < n; i++) readKey()]);
        case _dateTimeT:
          return DateTime.fromMillisecondsSinceEpoch(readInt(), isUtc: true);
        case _dateTimeTzT:
          final ms = readInt();
          final isUtc = readByte() > 0;
          final dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: isUtc);
          return dt;
        case _bigIntT:
          final s = readString(readByte());
          final v = BigInt.tryParse(s);
          if (v == null) throw _FrameError('Invalid BigInt');
          return v;
        case _durationT:
          return Duration(milliseconds: readInt());
      }
      final int userTypeId;
      if (t < _reservedTypeIds) {
        throw _FrameError('Unknown internal type id $t');
      } else if (t < 256) {
        userTypeId = t - _reservedTypeIds;
      } else if (t < 256 + _reservedExtendedTypeIds) {
        throw _FrameError('Unknown internal extended type id $t');
      } else {
        userTypeId = t - _reservedTypeIds - _reservedExtendedTypeIds;
      }
      return _readRecord(userTypeId);
    } finally {
      _depth--;
    }
  }

  HiveRecord _readRecord(int typeId) {
    try {
      final n = readByte();
      final fields = <int, Object?>{};
      for (var i = 0; i < n; i++) {
        final idx = readByte();
        fields[idx] = read();
      }
      return HiveRecord(typeId, fields);
    } on _FrameError catch (e) {
      throw _FrameError(
          'Type $typeId is not in generated-adapter layout (${e.message})',
          typeId);
    }
  }
}

/// AES-256-CBC + PKCS7 with a 16-byte IV prefix, as hive_ce `HiveAesCipher`.
class _HiveAesCbc {
  _HiveAesCbc(Uint8List key) : keyCrc = _keyCrc(key) {
    if (key.length != 32) {
      throw ArgumentError('Hive keys are 32 bytes');
    }
    _engine.init(false, KeyParameter(key));
  }

  final AESEngine _engine = AESEngine();
  final int keyCrc;

  static int _keyCrc(Uint8List key) => Crc32.compute(
      Uint8List.fromList(crypto.sha256.convert(key).bytes));

  Uint8List decrypt(Uint8List input) {
    if (input.length < 32 || (input.length - 16) % 16 != 0) {
      throw _FrameError('Encrypted value has invalid length');
    }
    final iv = input.sublist(0, 16);
    final out = Uint8List(input.length - 16);
    var prev = iv;
    for (var o = 16; o < input.length; o += 16) {
      _engine.processBlock(input, o, out, o - 16);
      for (var i = 0; i < 16; i++) {
        out[o - 16 + i] ^= prev[i];
      }
      prev = input.sublist(o, o + 16);
    }
    // hive_ce's own check: pad byte must be <= 16 and all pad bytes equal.
    final pad = out[out.length - 1];
    if (pad > 16) throw _FrameError('Invalid or corrupted pad block');
    for (var i = 0; i < pad; i++) {
      if (out[out.length - 1 - i] != pad) {
        throw _FrameError('Invalid or corrupted pad block');
      }
    }
    return Uint8List.sublistView(out, 0, out.length - pad);
  }
}

/// CRC-32 (IEEE, reflected) with a seed, matching hive_ce `Crc32.compute`.
class Crc32 {
  Crc32._();

  static final List<int> _table = List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
    return c;
  });

  static int compute(Uint8List bytes, {int crc = 0, int offset = 0, int? length}) {
    var c = crc ^ 0xffffffff;
    final end = offset + (length ?? bytes.length - offset);
    for (var i = offset; i < end; i++) {
      c = _table[(c ^ bytes[i]) & 0xff] ^ (c >> 8);
    }
    return c ^ 0xffffffff;
  }
}
