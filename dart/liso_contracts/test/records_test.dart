import 'dart:convert';
import 'dart:io';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:test/test.dart';

Object? _readJson(String name) =>
    jsonDecode(File('test/fixtures/$name').readAsStringSync());

Map<String, Object?>? _obj(Object? v) => v as Map<String, Object?>?;

void main() {
  final fixtures = _readJson('records.json')! as Map<String, Object?>;

  group('record payload fixtures', () {
    for (final r
        in (fixtures['records']! as List<Object?>)
            .cast<Map<String, Object?>>()) {
      test(r['name'], () {
        final type = r['record_type']! as String;
        final payload = parseRecordPayload(r['payload'], recordType: type);
        expect(payload.type, type);
        // Round-trips through the typed model.
        expect(jsonDecode(jsonEncode(payload.toJson())), equals(r['payload']));
        // Canonical bytes match TS.
        expect(canonicalRecordJson(r['payload']), r['canonical']);
        final bytes = encodeRecordPlaintext(payload);
        expect(utf8.decode(bytes), r['canonical']);
        expect(
          bytes.length,
          lessThanOrEqualTo(LisoLimits.maxRecordPlaintextBytes),
        );
        // Decodes back.
        final again = decodeRecordPlaintext(bytes, type);
        expect(again.toJson(), equals(payload.toJson()));
      });
    }
  });

  test('typed access to item fields', () {
    final item = (fixtures['records']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .first;
    final p = parseRecordPayload(item['payload']) as ItemRecord;
    expect(p.fields.length, 31);
    final otp = p.fields.whereType<ItemFieldTotp>().single;
    expect(otp.value!.algorithm, OtpAlgorithm.sha1);
    expect(otp.value!.period, 30);
    expect(p.fields.whereType<ItemFieldSlider>().single.value, 30.5);
    expect(p.fields.map((f) => f.id), contains('username'));
    expect(p.urls.first.match, UrlMatch.domain);
    expect(p.legacy!.richTextDelta!['rich'], startsWith('[{'));
  });

  test('number formatting matches ECMAScript', () {
    for (final n
        in (fixtures['numbers']! as List<Object?>)
            .cast<Map<String, Object?>>()) {
      expect(
        canonicalRecordJson(n['value']),
        n['expected'],
        reason: '${n['value']}',
      );
    }
    for (final n in fixtures['rejected_numbers']! as List<Object?>) {
      expect(() => canonicalRecordJson(n), throwsArgumentError, reason: '$n');
    }
    expect(canonicalRecordJson(-0.0), '0');
    expect(() => canonicalRecordJson(double.nan), throwsArgumentError);
  });

  test('key order and escaping match TS', () {
    final k = fixtures['key_order']! as Map<String, Object?>;
    expect(canonicalRecordJson(k['value']), k['expected']);
  });

  group('codec errors', () {
    final folder =
        (fixtures['records']! as List<Object?>)
                .cast<Map<String, Object?>>()
                .firstWhere((r) => r['record_type'] == 'folder')['payload']!
            as Map<String, Object?>;
    test('type mismatch', () {
      expect(
        () => parseRecordPayload(folder, recordType: 'item'),
        throwsA(
          isA<RecordCodecException>().having(
            (e) => e.code,
            'code',
            RecordCodecErrorCode.typeMismatch,
          ),
        ),
      );
    });
    test('schema too new keeps the raw JSON', () {
      expect(
        () => parseRecordPayload({...folder, 'schema': 99}),
        throwsA(
          isA<RecordCodecException>()
              .having((e) => e.code, 'code', RecordCodecErrorCode.schemaTooNew)
              .having((e) => e.raw, 'raw', isNotNull),
        ),
      );
    });
    test('missing key', () {
      expect(
        () => parseRecordPayload({...folder}..remove('name')),
        throwsA(
          isA<RecordCodecException>().having(
            (e) => e.code,
            'code',
            RecordCodecErrorCode.invalidRecord,
          ),
        ),
      );
    });
    test('too large', () {
      final big = FolderRecord.fromJson(folder);
      final huge = VaultMetaRecord(
        schema: 1,
        nameValue: big.nameValue,
        icon: null,
        color: null,
        description: 'x' * (LisoLimits.maxRecordPlaintextBytes + 1),
        updatedAt: 1,
      );
      expect(
        () => encodeRecordPlaintext(huge),
        throwsA(
          isA<RecordCodecException>().having(
            (e) => e.code,
            'code',
            RecordCodecErrorCode.tooLarge,
          ),
        ),
      );
    });
    test('bad json', () {
      expect(
        () => decodeRecordPlaintext(utf8.encode('{nope'), 'folder'),
        throwsA(
          isA<RecordCodecException>().having(
            (e) => e.code,
            'code',
            RecordCodecErrorCode.invalidJson,
          ),
        ),
      );
    });
  });

  test('constants', () {
    expect(LisoRecordSchemas.item, 1);
    expect(LisoRecordSchemas.byType.keys, lisoRecordTypes);
    expect(
      LisoSingletonRecordIds.vaultMeta,
      '00000000-0000-0000-0000-000000000001',
    );
    expect(LisoLimits.maxRecordPlaintextBytes, 262103);
  });

  group('merge vectors', () {
    final vectors = (_readJson('merge-vectors.json')! as List<Object?>)
        .cast<Map<String, Object?>>();
    for (final v in vectors) {
      test(v['name'], () {
        final base = _obj(v['base']);
        final local = _obj(v['local'])!;
        final remote = _obj(v['remote'])!;
        if (v['error'] == true) {
          expect(
            () => mergeRecordJson(base, local, remote),
            throwsA(isA<MergeException>()),
          );
          return;
        }
        final r = mergeRecordJson(base, local, remote);
        expect(jsonDecode(jsonEncode(r.record)), equals(v['expected']));
        expect(jsonDecode(jsonEncode(r.conflicts)), equals(v['conflicts']));
        // Canonical bytes equal too (no float/int drift).
        expect(
          canonicalRecordJson(r.record),
          canonicalRecordJson(v['expected']),
        );

        // Typed API gives the same.
        final typed = mergeRecord(
          base == null ? null : RecordPayload.fromJson(base),
          RecordPayload.fromJson(local),
          RecordPayload.fromJson(remote),
        );
        expect(
          canonicalRecordJson(typed.record.toJson()),
          canonicalRecordJson(v['expected']),
        );
        expect(
          typed.conflicts.length,
          (v['conflicts']! as List<Object?>).length,
        );
      });
    }
  });

  group('merge properties', () {
    final records = (fixtures['records']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .map((r) => r['payload']! as Map<String, Object?>);
    for (final p in records) {
      test('identity for ${p['type']}', () {
        // merge(b, x, x) = x; merge(b, b, r) = r; merge(b, l, b) = l.
        final r = mergeRecordJson(p, p, p);
        expect(canonicalRecordJson(r.record), canonicalRecordJson(p));
        expect(r.conflicts, isEmpty);
      });
    }
  });
}
