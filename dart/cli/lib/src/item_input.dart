// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';

import 'context.dart';
import 'items_view.dart';
import 'output.dart';

/// Converts text to the JSON value a field of [type] stores.
Object? convertFieldValue(String type, Object? v) {
  if (v is! String) return v;
  switch (type) {
    case 'toggle':
      return const {'1', 'true', 'yes', 'y', 'on'}.contains(v.toLowerCase());
    case 'slider':
      return double.tryParse(v) ?? (throw FormatException('not a number: slider field'));
    case 'tags':
      return v.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toSet().toList();
    case 'totp':
      if (v.isEmpty) return null;
      try {
        if (v.toLowerCase().startsWith('otpauth://')) {
          final t = Otp.parseUri(v).totp;
          if (t == null) throw const FormatException('not a TOTP URI');
          return t.toJson();
        }
        return TotpValue(
          secret: Otp.normalizeSecret(v),
          algorithm: OtpAlgorithm.sha1,
          digits: 6,
          period: 30,
        ).toJson();
      } on Object {
        throw const FormatException('totp needs an otpauth:// URI or a base32 secret');
      }
    case 'address':
      return parseAddressValue(v);
    case 'coordinates' || 'hotp' || 'passkey' || 'sshKey' || 'file':
      throw FormatException('fields of type $type cannot be set from text');
    default:
      return v;
  }
}

/// The parts of an `address` field value (contracts `AddressValue`), in display order.
const List<String> addressParts = ['street1', 'street2', 'city', 'state', 'zip', 'country'];

const String _addressHelp =
    'address takes a JSON object with street1, street2, city, state, zip and country '
    '(e.g. {"city":"Lisbon"}), or set one part with address.city=Lisbon';

/// Parses an address given as a JSON object of [addressParts] (missing parts stay empty).
Map<String, Object?> parseAddressValue(String text) {
  if (text.trim().isEmpty) return {for (final p in addressParts) p: null};
  final Object? j;
  try {
    j = jsonDecode(text);
  } on FormatException {
    throw const FormatException(_addressHelp);
  }
  if (j is! Map) throw const FormatException(_addressHelp);
  final out = <String, Object?>{for (final p in addressParts) p: null};
  for (final e in j.entries) {
    final k = '${e.key}';
    if (!addressParts.contains(k)) {
      throw FormatException('unknown address part "$k" (use ${addressParts.join(', ')})');
    }
    final v = e.value;
    if (v != null && v is! String) throw FormatException('address $k must be a string');
    out[k] = v == null || (v as String).isEmpty ? null : v;
  }
  return out;
}

/// [current] (an address value or null) with [part] set to [value] (empty clears it).
Map<String, Object?> withAddressPart(Object? current, String part, String value) {
  if (!addressParts.contains(part)) {
    throw FormatException('unknown address part "$part" (use ${addressParts.join(', ')})');
  }
  final base = <String, Object?>{for (final p in addressParts) p: null};
  if (current is Map) {
    for (final p in addressParts) {
      if (current[p] case final String s when s.isNotEmpty) base[p] = s;
    }
  }
  base[part] = value.isEmpty ? null : value;
  return base;
}

/// A `--field key=value` style assignment.
class FieldAssignment {
  FieldAssignment(this.name, this.value, {this.secret = false, this.type});
  final String name;
  final String value;
  final bool secret;

  /// Field type when this creates a custom field (default `secretText` / `textField`).
  final String? type;
}

/// Parses `key=value`, `key=@file` and `key=@-` (stdin). `@@x` is a literal `@x`.
Future<FieldAssignment> parseAssignment(CliContext ctx, String raw, {bool secret = false}) async {
  final i = raw.indexOf('=');
  if (i <= 0) throw FormatException('expected key=value, got "${raw.split('=').first}"');
  final name = raw.substring(0, i).trim();
  var value = raw.substring(i + 1);
  if (value.startsWith('@@')) {
    value = value.substring(1);
  } else if (value == '@-') {
    value = utf8.decode(await ctx.io.readAllStdin());
    if (value.endsWith('\n')) value = value.substring(0, value.length - 1);
  } else if (value.startsWith('@')) {
    final f = File(value.substring(1));
    if (!f.existsSync()) throw FormatException('file for field "$name" not found');
    value = f.readAsStringSync();
    if (value.endsWith('\n')) value = value.substring(0, value.length - 1);
  }
  return FieldAssignment(name, value, secret: secret);
}

/// Template field for [name] (key or label, case-insensitive).
TemplateField? templateField(Template t, String name) {
  final n = name.toLowerCase();
  for (final f in t.fields) {
    if (f.key != null && f.key!.toLowerCase() == n) return f;
  }
  for (final f in t.fields) {
    if (f.key != null && (f.label ?? '').toLowerCase() == n) return f;
  }
  return null;
}

/// Item fields described in JSON or flags, applied to a new or existing item.
class ItemInput {
  String? template;
  String? title;
  String? vault;
  String? folder;
  bool clearFolder = false;
  List<String>? tags;
  final List<String> addTags = [];
  final List<String> removeTags = [];
  bool? favorite;
  List<String>? urls;

  /// URLs with match types; wins over [urls] when set.
  List<ItemUrl>? urlEntries;
  String? notes;
  final List<FieldAssignment> fields = [];
  final List<String> generate = [];

  /// Reads `{template, title, vault, folder, tags, favorite, urls, notes, fields: {k: v},
  /// secrets: {k: v}}`.
  void applyJson(Map<String, Object?> j) {
    template = j['template'] as String? ?? template;
    title = j['title'] as String? ?? title;
    vault = j['vault'] as String? ?? vault;
    if (j.containsKey('folder')) {
      folder = j['folder'] as String?;
      clearFolder = folder == null;
    }
    if (j['tags'] is List) tags = [for (final t in j['tags']! as List) '$t'];
    favorite = j['favorite'] as bool? ?? favorite;
    if (j['urls'] is List) {
      final list = j['urls']! as List;
      if (list.any((u) => u is Map)) {
        urlEntries = [for (final u in list) parseUrlEntry(u)];
      } else {
        urls = [for (final u in list) '$u'];
      }
    }
    notes = j['notes'] as String? ?? notes;
    for (final key in const ['fields', 'secrets']) {
      final m = j[key];
      if (m is Map) {
        for (final e in m.entries) {
          final v = e.value;
          fields.add(FieldAssignment(
            '${e.key}',
            v is String ? v : jsonEncode(v),
            secret: key == 'secrets',
          ));
        }
      }
    }
  }
}

/// Applies [input] to [item] (field values, custom fields, metadata). Unknown field names become
/// custom fields (`secretText` for `--secret`, else `textField`).
ItemRecord applyItemInput(Liso l, ItemRecord item, ItemInput input, {required String vaultId}) {
  final t = l.packs.template(item.template.templateId);
  var fields = [...item.fields];
  int indexOf(String name) {
    var idx = -1;
    final f = findField(l, item.copyWithFields(fields), name);
    if (f != null) idx = fields.indexWhere((x) => x.id == f.id);
    if (idx < 0 && t != null) {
      final tf = templateField(t, name);
      if (tf != null) idx = fields.indexWhere((x) => x.id == tf.key);
    }
    return idx;
  }

  for (final a in input.fields) {
    final idx = indexOf(a.name);
    // `address.city=...` sets one part of an address field (key or label before the dot).
    final dot = a.name.lastIndexOf('.');
    if (idx < 0 && dot > 0) {
      final base = indexOf(a.name.substring(0, dot));
      if (base >= 0 && fields[base].type == 'address') {
        final cur = fields[base];
        fields[base] = withFieldValue(
          cur,
          withAddressPart(fieldValue(cur), a.name.substring(dot + 1).trim().toLowerCase(), a.value),
        );
        continue;
      }
    }
    if (idx >= 0) {
      final cur = fields[idx];
      fields[idx] = withFieldValue(cur, convertFieldValue(cur.type, a.value));
    } else {
      final type = a.type ?? (a.secret ? 'secretText' : 'textField');
      fields.add(makeField(
        type: type,
        id: newUuidV7(),
        label: a.name,
        sensitive: a.secret || secretFieldTypes.contains(type),
        value: convertFieldValue(type, a.value),
      ));
    }
  }
  for (final g in input.generate) {
    final f = findField(l, item.copyWithFields(fields), g) ??
        (throw CliException(ExitCodes.usage, 'no field "$g" to generate'));
    final tf = t == null ? null : templateField(t, f.id);
    final secret = tf?.generator != null && l.packs.policy(tf!.generator!) != null
        ? l.generator.generateWithPolicy(tf.generator!)
        : l.generator.generate();
    final idx = fields.indexWhere((x) => x.id == f.id);
    fields[idx] = withFieldValue(f, secret.value);
  }
  var tags = input.tags ?? [...item.tags];
  tags = {...tags, ...input.addTags}.where((x) => !input.removeTags.contains(x)).toList();
  String? folderId = item.folderId;
  if (input.clearFolder) {
    folderId = null;
  } else if (input.folder != null) {
    folderId = (resolveFolder(l, vaultId, input.folder!) ??
            (throw CliException(ExitCodes.notFound, 'no folder "${input.folder}"')))
        .id;
  }
  return patchItem(item, {
    'title': ?input.title,
    'fields': [for (final f in fields) f.toJson()],
    'tags': tags,
    'folder_id': folderId,
    'favorite': ?input.favorite,
    if (input.urlEntries != null)
      'urls': [for (final u in input.urlEntries!) u.toJson()]
    else if (input.urls != null)
      'urls': [for (final u in input.urls!) ItemUrl(url: u, match: UrlMatch.domain).toJson()],
    'notes': ?input.notes,
  });
}

/// `"https://x"` or `{"url": "https://x", "match": "domain|host|exact|never"}`.
ItemUrl parseUrlEntry(Object? v) {
  if (v is String) return ItemUrl(url: v, match: UrlMatch.domain);
  if (v is Map && v['url'] is String) {
    final m = v['match'];
    UrlMatch match = UrlMatch.domain;
    if (m != null) {
      if (m is! String) throw const FormatException('url match must be a string');
      try {
        match = UrlMatch.fromJson(m);
      } on FormatException {
        throw const FormatException('url match must be domain, host, exact or never');
      }
    }
    return ItemUrl(url: v['url']! as String, match: match);
  }
  throw const FormatException('each url is a string or {"url", "match"}');
}

extension on ItemRecord {
  ItemRecord copyWithFields(List<ItemField> f) =>
      patchItem(this, {'fields': [for (final x in f) x.toJson()]});
}

/// Pushes local writes to the server now; on failure they stay queued for the next sync.
Future<void> pushChanges(CliContext ctx, Liso l) async {
  final s = l.sync;
  if (s == null) return;
  try {
    await s.flush();
  } on Object catch (e) {
    ctx.printer.note('warning: saved locally; sync failed (${mapError(e, debug: ctx.debug).message})');
  }
}
