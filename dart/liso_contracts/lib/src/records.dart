// SPDX-License-Identifier: Apache-2.0
//
// Hand-written codec for decrypted record payloads. Must stay byte-identical with
// `packages/contracts/src/records.ts` (checked by test/fixtures/records.json).
import 'dart:convert';
import 'dart:typed_data';

import 'models.g.dart';
import 'protocol.g.dart';

/// Server-visible record types, in the same order as `RECORD_TYPES` in TS.
const List<String> lisoRecordTypes = [
  'item',
  'folder',
  'template',
  'file_manifest',
  'vault_meta',
  'installed_pack',
  'generator_history',
  'settings',
];

/// Max entries kept in an item's `password_history`.
const int maxPasswordHistory = 50;

/// Max entries kept in `generator_history.entries`.
const int maxGeneratorHistory = 200;

const int _maxSafeInteger = 9007199254740991;

/// Canonical JSON for record plaintexts (RFC 8785 subset), identical to TS
/// `canonicalRecordJson`: keys sorted by UTF-16 code units, no whitespace, numbers in
/// ECMAScript shortest form (`1`, `0.5`, `1e-7`), safe integers only, no NaN/Infinity.
/// `null` map values are kept; drop optional fields before calling (generated `toJson` does).
String canonicalRecordJson(Object? value) {
  if (value == null) return 'null';
  if (value is String) return jsonEncode(value);
  if (value is bool) return value ? 'true' : 'false';
  if (value is int) {
    if (value.abs() > _maxSafeInteger) {
      throw ArgumentError(
        'canonicalRecordJson: integer outside the safe range',
      );
    }
    return value.toString();
  }
  if (value is double) return _canonicalDouble(value);
  if (value is List<Object?>) {
    return '[${value.map(canonicalRecordJson).join(',')}]';
  }
  if (value is Map<String, Object?>) {
    final keys = value.keys.toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${canonicalRecordJson(value[k])}').join(',')}}';
  }
  throw ArgumentError(
    'canonicalRecordJson: unsupported type ${value.runtimeType}',
  );
}

String _canonicalDouble(double d) {
  if (!d.isFinite) {
    throw ArgumentError('canonicalRecordJson: non-finite number');
  }
  if (d == d.truncateToDouble()) {
    if (d.abs() > _maxSafeInteger) {
      throw ArgumentError(
        'canonicalRecordJson: integer outside the safe range',
      );
    }
    return d.toInt().toString(); // also maps -0.0 to "0"
  }
  // Dart's shortest round-trip form matches ECMAScript Number#toString for non-integers
  // below 2^53 (exponent form below 1e-6, e.g. "1e-7", "2.5e-7").
  return d.toString();
}

/// Why a payload could not be encoded or decoded.
enum RecordCodecErrorCode {
  invalidJson,
  invalidRecord,
  typeMismatch,
  schemaTooNew,
  tooLarge,
}

final class RecordCodecException implements Exception {
  RecordCodecException(this.code, this.message, [this.raw]);

  final RecordCodecErrorCode code;
  final String message;

  /// For [RecordCodecErrorCode.schemaTooNew]: the decoded JSON, to show read-only.
  final Object? raw;

  @override
  String toString() => 'RecordCodecException(${code.name}): $message';
}

/// Decodes a JSON value into a typed payload, checking its `type` against [recordType] and its
/// `schema` against [LisoRecordSchemas]. Validation is structural (types and required keys);
/// the TS zod schemas additionally check patterns and lengths.
RecordPayload parseRecordPayload(Object? json, {String? recordType}) {
  if (json is! Map<String, Object?>) {
    throw RecordCodecException(
      RecordCodecErrorCode.invalidRecord,
      'payload is not an object',
    );
  }
  final type = json['type'];
  final schema = json['schema'];
  final max = LisoRecordSchemas.byType[type];
  if (max != null && schema is num && schema > max) {
    throw RecordCodecException(
      RecordCodecErrorCode.schemaTooNew,
      '$type schema $schema > supported $max; keep it read-only',
      json,
    );
  }
  final RecordPayload payload;
  try {
    payload = RecordPayload.fromJson(json);
  } on FormatException catch (e) {
    throw RecordCodecException(RecordCodecErrorCode.invalidRecord, e.message);
  } on TypeError catch (e) {
    throw RecordCodecException(
      RecordCodecErrorCode.invalidRecord,
      e.toString(),
    );
  }
  if (payload.schema < 1) {
    throw RecordCodecException(
      RecordCodecErrorCode.invalidRecord,
      'schema must be >= 1',
    );
  }
  if (recordType != null && payload.type != recordType) {
    throw RecordCodecException(
      RecordCodecErrorCode.typeMismatch,
      'payload type ${payload.type} != record_type $recordType',
    );
  }
  return payload;
}

/// The plaintext bytes to encrypt: canonical JSON, at most
/// [LisoLimits.maxRecordPlaintextBytes] bytes.
Uint8List encodeRecordPlaintext(RecordPayload payload) {
  final bytes = utf8.encode(canonicalRecordJson(payload.toJson()));
  if (bytes.length > LisoLimits.maxRecordPlaintextBytes) {
    throw RecordCodecException(
      RecordCodecErrorCode.tooLarge,
      'record plaintext is ${bytes.length} bytes '
      '(max ${LisoLimits.maxRecordPlaintextBytes}); move content to files',
    );
  }
  return bytes;
}

/// Parses decrypted plaintext; checks the payload type against the AAD's [recordType].
RecordPayload decodeRecordPlaintext(List<int> bytes, String recordType) {
  if (bytes.length > LisoLimits.maxRecordPlaintextBytes) {
    throw RecordCodecException(
      RecordCodecErrorCode.tooLarge,
      'record plaintext over the limit',
    );
  }
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException catch (e) {
    throw RecordCodecException(RecordCodecErrorCode.invalidJson, e.message);
  }
  return parseRecordPayload(json, recordType: recordType);
}
