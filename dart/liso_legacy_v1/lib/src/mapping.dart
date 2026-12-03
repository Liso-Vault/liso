import 'hive/hive_reader.dart';
import 'model/legacy_models.dart';

/// Thrown by mappers for one malformed entry; the importer records it and
/// moves on.
class MappingError implements Exception {
  MappingError(this.message);

  final String message;

  @override
  String toString() => message;
}

// v1 Hive type IDs.
const typeItem = 0;
const typeGroup = 10;
const typeCategory = 11;
const typeField = 20;
const typeFieldData = 21;
const typeChoice = 22;
const typeAppDomain = 30;
const typeHiveDomain = 31;
const typeMetadata = 220;
const typeMetadataApp = 221;
const typeMetadataDevice = 222;

/// Type IDs used before git 756bc7c (2022-05-28) with different layouts.
const preRenumberingTypeIds = {1, 2, 3, 4, 12};

// ---------------------------------------------------------------- helpers

T _as<T>(Object? v, String what) {
  if (v is T) return v;
  throw MappingError('$what: expected $T, got ${v.runtimeType}');
}

String _str(Object? v, String what) => _as<String>(v, what);

String _strOr(Object? v, String what, [String fallback = '']) =>
    v == null ? fallback : _str(v, what);

String? _strN(Object? v, String what) => v == null ? null : _str(v, what);

bool _bool(Object? v, String what) => _as<bool>(v, what);

bool _boolOr(Object? v, String what, bool fallback) =>
    v == null ? fallback : _bool(v, what);

List<String> _strList(Object? v, String what) =>
    [for (final e in _as<Iterable<Object?>>(v, what)) _str(e, '$what[]')];

List<String>? _strListN(Object? v, String what) =>
    v == null ? null : _strList(v, what);

Map<String, Object?>? _stringMapN(Object? v, String what) {
  if (v == null) return null;
  final m = _as<Map<Object?, Object?>>(v, what);
  return {for (final e in m.entries) _str(e.key, '$what key'): _plain(e.value)};
}

/// Normalizes nested Hive/JSON values to plain JSON-like Dart values.
Object? _plain(Object? v) {
  if (v is Map) {
    return {for (final e in v.entries) e.key.toString(): _plain(e.value)};
  }
  if (v is Set) return v.map(_plain).toList();
  if (v is List) return v.map(_plain).toList();
  if (v is DateTime) return v.toUtc().toIso8601String();
  return v;
}

DateTime _date(Object? v, String what) {
  if (v is DateTime) return v.toUtc();
  if (v is String) {
    final d = DateTime.tryParse(v);
    if (d != null) return d.toUtc();
  }
  throw MappingError('$what: expected a date');
}

// ---------------------------------------------------------------- JSON

LegacyMetadata metadataFromJson(Object? json) {
  final m = _as<Map<String, Object?>>(json, 'metadata');
  final d = _as<Map<String, Object?>>(m['device'], 'metadata.device');
  final a = _as<Map<String, Object?>>(m['app'], 'metadata.app');
  return LegacyMetadata(
    device: LegacyDevice(
      id: _strOr(d['id'], 'device.id'),
      name: _strN(d['name'], 'device.name'),
      model: _strOr(d['model'], 'device.model'),
      platform: _strOr(d['platform'], 'device.platform'),
      osVersion: _strOr(d['osVersion'], 'device.osVersion'),
      info: _stringMapN(d['info'], 'device.info'),
    ),
    app: LegacyAppInfo(
      appName: _strOr(a['appName'], 'app.appName'),
      packageName: _strOr(a['packageName'], 'app.packageName'),
      version: _strOr(a['version'], 'app.version'),
      buildNumber: _strOr(a['buildNumber'], 'app.buildNumber'),
    ),
    createdTime: _date(m['createdTime'], 'metadata.createdTime'),
    updatedTime: _date(m['updatedTime'], 'metadata.updatedTime'),
  );
}

LegacyField fieldFromJson(Object? json) {
  final f = _as<Map<String, Object?>>(json, 'field');
  final data = _as<Map<String, Object?>>(f['data'], 'field.data');
  final choices = data['choices'];
  return LegacyField(
    identifier: _strOr(f['identifier'], 'field.identifier'),
    rawType: _str(f['type'], 'field.type'),
    reserved: _boolOr(f['reserved'], 'field.reserved', true),
    required: _boolOr(f['required'], 'field.required', false),
    readOnly: _boolOr(f['read_only'], 'field.read_only', false),
    // v1 fromJson coerced missing label/hint/value to ''.
    label: _strOr(data['label'], 'data.label'),
    hint: _strOr(data['hint'], 'data.hint'),
    rawValue: _strOr(data['value'], 'data.value'),
    choices: choices == null
        ? null
        : [
            for (final c in _as<List<Object?>>(choices, 'data.choices'))
              LegacyChoice(
                name: _strOr(_as<Map<String, Object?>>(c, 'choice')['name'],
                    'choice.name'),
                value: _strOr((c as Map<String, Object?>)['value'],
                    'choice.value'),
              ),
          ],
    extra: _stringMapN(data['extra'], 'data.extra'),
  );
}

List<LegacyField> _fieldsFromJson(Object? v) =>
    [for (final f in _as<List<Object?>>(v, 'fields')) fieldFromJson(f)];

LegacyItem itemFromJson(Object? json) {
  final j = _as<Map<String, Object?>>(json, 'item');
  return LegacyItem(
    identifier: _str(j['identifier'], 'identifier'),
    groupId: _strOr(j['group_id'], 'group_id'),
    category: _strOr(j['category'], 'category'),
    title: _strOr(j['title'], 'title'),
    iconUrl: _strOr(j['icon_url'], 'icon_url'),
    fields: _fieldsFromJson(j['fields']),
    favorite: _boolOr(j['favorite'], 'favorite', false),
    protected: _boolOr(j['protected'], 'protected', false),
    trashed: _boolOr(j['trashed'], 'trashed', false),
    deleted: _boolOr(j['deleted'], 'deleted', false),
    reserved: _boolOr(j['reserved'], 'reserved', false),
    hidden: _boolOr(j['hidden'], 'hidden', false),
    tags: _strListN(j['tags'], 'tags') ?? const [],
    sharedVaultIds:
        _strListN(j['shared_vault_ids'], 'shared_vault_ids') ?? const [],
    attachments: [
      for (final a in _strListN(j['attachments'], 'attachments') ?? const <String>[])
        LegacyAttachmentRef(a),
    ],
    metadata: metadataFromJson(j['metadata']),
    appIds: _strListN(j['app_ids'], 'app_ids'),
    uris: _strListN(j['uris'], 'uris'),
  );
}

LegacyGroup groupFromJson(Object? json) {
  final j = _as<Map<String, Object?>>(json, 'group');
  return LegacyGroup(
    id: _str(j['id'], 'group.id'),
    iconUrl: _strOr(j['icon_url'], 'group.icon_url'),
    name: _strOr(j['name'], 'group.name'),
    description: _strOr(j['description'], 'group.description'),
    reserved: _boolOr(j['reserved'], 'group.reserved', false),
    deleted: _boolOr(j['deleted'], 'group.deleted', false),
    metadata: j['metadata'] == null ? null : metadataFromJson(j['metadata']),
  );
}

LegacyCategory categoryFromJson(Object? json) {
  final j = _as<Map<String, Object?>>(json, 'category');
  return LegacyCategory(
    id: _str(j['id'], 'category.id'),
    iconUrl: _strOr(j['icon_url'], 'category.icon_url'),
    name: _strOr(j['name'], 'category.name'),
    description: _strOr(j['description'], 'category.description'),
    significant: _strOr(j['significant'], 'category.significant'),
    fields: j['fields'] == null ? const [] : _fieldsFromJson(j['fields']),
    reserved: _boolOr(j['reserved'], 'category.reserved', false),
    deleted: _boolOr(j['deleted'], 'category.deleted', false),
    metadata: j['metadata'] == null ? null : metadataFromJson(j['metadata']),
  );
}

// ---------------------------------------------------------------- Hive

HiveRecord _rec(Object? v, int typeId, String what) {
  final r = _as<HiveRecord>(v, what);
  if (r.typeId != typeId) {
    throw MappingError('$what: expected typeId $typeId, got ${r.typeId}');
  }
  return r;
}

LegacyMetadata metadataFromHive(Object? v) {
  final m = _rec(v, typeMetadata, 'metadata').fields;
  final d = _rec(m[0], typeMetadataDevice, 'metadata.device').fields;
  final a = _rec(m[1], typeMetadataApp, 'metadata.app').fields;
  return LegacyMetadata(
    device: LegacyDevice(
      id: _strOr(d[0], 'device.id'),
      name: _strN(d[1], 'device.name'),
      model: _strOr(d[2], 'device.model'),
      platform: _strOr(d[3], 'device.platform'),
      osVersion: _strOr(d[4], 'device.osVersion'),
      info: _stringMapN(d[5], 'device.info'),
    ),
    app: LegacyAppInfo(
      appName: _strOr(a[0], 'app.appName'),
      packageName: _strOr(a[1], 'app.packageName'),
      version: _strOr(a[2], 'app.version'),
      buildNumber: _strOr(a[3], 'app.buildNumber'),
    ),
    createdTime: _date(m[2], 'metadata.createdTime'),
    updatedTime: _date(m[3], 'metadata.updatedTime'),
  );
}

LegacyField fieldFromHive(Object? v) {
  final f = _rec(v, typeField, 'field').fields;
  final data = _rec(f[5], typeFieldData, 'field.data').fields;
  final choices = data[3];
  return LegacyField(
    identifier: _strOr(f[0], 'field.identifier'),
    rawType: _str(f[1], 'field.type'),
    reserved: _boolOr(f[2], 'field.reserved', true),
    required: _boolOr(f[3], 'field.required', false),
    readOnly: _boolOr(f[4], 'field.readOnly', false),
    label: _strN(data[0], 'data.label'),
    hint: _strN(data[1], 'data.hint'),
    rawValue: _strN(data[2], 'data.value'),
    choices: choices == null
        ? null
        : [
            for (final c in _as<List<Object?>>(choices, 'data.choices'))
              () {
                final cf = _rec(c, typeChoice, 'choice').fields;
                return LegacyChoice(
                  name: _strOr(cf[0], 'choice.name'),
                  value: _strOr(cf[1], 'choice.value'),
                );
              }(),
          ],
    extra: _stringMapN(data[4], 'data.extra'),
  );
}

List<LegacyField> _fieldsFromHive(Object? v) =>
    [for (final f in _as<List<Object?>>(v, 'fields')) fieldFromHive(f)];

LegacyItem itemFromHive(HiveRecord r) {
  if (r.typeId != typeItem) throw MappingError('Not an item record');
  final f = r.fields;
  final domains = f[16];
  return LegacyItem(
    identifier: _str(f[0], 'identifier'),
    groupId: _strOr(f[1], 'groupId'),
    category: _strOr(f[2], 'category'),
    title: _strOr(f[3], 'title'),
    iconUrl: _strOr(f[4], 'iconUrl'),
    fields: _fieldsFromHive(f[5]),
    favorite: _boolOr(f[6], 'favorite', false),
    protected: _boolOr(f[7], 'protected', false),
    trashed: _boolOr(f[8], 'trashed', false),
    deleted: _boolOr(f[9], 'deleted', false),
    reserved: _boolOr(f[10], 'reserved', false),
    hidden: _boolOr(f[11], 'hidden', false),
    tags: _strListN(f[12], 'tags') ?? const [],
    sharedVaultIds: _strListN(f[13], 'sharedVaultIds') ?? const [],
    attachments: [
      for (final a in _strListN(f[14], 'attachments') ?? const <String>[])
        LegacyAttachmentRef(a),
    ],
    metadata: metadataFromHive(f[15]),
    appIds: _strListN(f[17], 'appIds'),
    uris: _strListN(f[18], 'uris'),
    legacyDomainCount: domains is List ? domains.length : 0,
  );
}

LegacyGroup groupFromHive(HiveRecord r) {
  if (r.typeId != typeGroup) throw MappingError('Not a group record');
  final f = r.fields;
  return LegacyGroup(
    id: _str(f[0], 'group.id'),
    iconUrl: _strOr(f[1], 'group.iconUrl'),
    name: _strOr(f[2], 'group.name'),
    description: _strOr(f[3], 'group.description'),
    reserved: _boolOr(f[4], 'group.reserved', false),
    deleted: _boolOr(f[6], 'group.deleted', false),
    metadata: f[5] == null ? null : metadataFromHive(f[5]),
  );
}

LegacyCategory categoryFromHive(HiveRecord r) {
  if (r.typeId != typeCategory) throw MappingError('Not a category record');
  final f = r.fields;
  return LegacyCategory(
    id: _str(f[0], 'category.id'),
    iconUrl: _strOr(f[1], 'category.iconUrl'),
    name: _strOr(f[2], 'category.name'),
    description: _strOr(f[3], 'category.description'),
    significant: _strOr(f[4], 'category.significant'),
    fields: f[5] == null ? const [] : _fieldsFromHive(f[5]),
    reserved: _boolOr(f[6], 'category.reserved', false),
    deleted: _boolOr(f[8], 'category.deleted', false),
    metadata: f[7] == null ? null : metadataFromHive(f[7]),
  );
}
