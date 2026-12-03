// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import 'items_view.dart';
import 'plan.dart';

/// A secret reference: `liso://<vault>/<item>/<field>` or `liso://<item>/<field>` (any vault).
///
/// Each part is percent-encoded when it holds `/`, spaces or `%`. The vault is an id or a name,
/// the item an id or an exact title (case-insensitive), the field a template key, a label or
/// an id. `password`, `username`, `totp` (the current code), `notes` and `uri` also work for
/// items without a field of that name.
class SecretRef {
  SecretRef({
    this.vault,
    required this.item,
    required this.field,
    required this.text,
  });

  final String? vault;
  final String item;
  final String field;

  /// The reference as written.
  final String text;

  static const String scheme = 'liso://';

  /// Matches references inside a template (`{{ liso://... }}` in `liso inject`).
  static final RegExp templatePattern = RegExp(
    r'\{\{\s*(liso://[^\s}]+)\s*\}\}',
  );

  static bool looksLike(String s) => s.startsWith(scheme);

  /// Parses [text]; throws [FormatException] when it is not a well-formed reference.
  static SecretRef parse(String text) {
    final t = text.trim();
    if (!t.startsWith(scheme)) {
      throw const FormatException('a secret reference starts with liso://');
    }
    final rest = t.substring(scheme.length);
    final parts = rest.split('/');
    if (parts.length < 2 || parts.length > 3 || parts.any((p) => p.isEmpty)) {
      throw const FormatException(
        'use liso://<vault>/<item>/<field> or liso://<item>/<field>',
      );
    }
    String dec(String p) {
      try {
        return Uri.decodeComponent(p);
      } on ArgumentError {
        throw const FormatException(
          'bad percent-encoding in a secret reference',
        );
      }
    }

    final d = [for (final p in parts) dec(p)];
    return parts.length == 3
        ? SecretRef(vault: d[0], item: d[1], field: d[2], text: t)
        : SecretRef(item: d[0], field: d[1], text: t);
  }

  @override
  String toString() => text;
}

/// Why a reference could not be resolved (message has no secret values).
class RefException implements Exception {
  const RefException(this.message, {this.notFound = true});
  final String message;
  final bool notFound;
  @override
  String toString() => message;
}

/// Finds the item a reference names among [candidates] (scope already applied).
VaultItem findRefItem(Liso l, SecretRef ref, Iterable<VaultItem> candidates) {
  var c = candidates;
  if (ref.vault != null) {
    final v = ref.vault!;
    final vl = v.toLowerCase();
    c = c.where(
      (vi) =>
          vi.vaultId == v ||
          (l.sharing.vaultName(vi.vaultId) ?? '').toLowerCase() == vl,
    );
  }
  final list = c.toList();
  for (final vi in list) {
    if (vi.item.id == ref.item) return vi;
  }
  final q = ref.item.toLowerCase();
  final byTitle = [
    for (final vi in list)
      if (vi.item.title.toLowerCase() == q) vi,
  ];
  if (byTitle.length == 1) return byTitle.single;
  if (byTitle.length > 1) {
    throw RefException(
      'several items match ${ref.text}; use the item id',
      notFound: false,
    );
  }
  throw RefException('no item matches ${ref.text}');
}

/// Whether [fieldName] on [vi] would produce a TOTP code.
bool refNeedsTotp(Liso l, VaultItem vi, String fieldName) {
  final f = findField(l, vi.item, fieldName);
  if (f != null) return f.type == 'totp';
  return fieldName.toLowerCase() == 'totp';
}

/// The field (or built-in value) a reference names; returns its text value and the field label
/// used for approvals and audit.
({String value, String label, ItemField? field}) refValue(
  Liso l,
  VaultItem vi,
  String fieldName, {
  bool allowTotp = true,
}) {
  final i = vi.item;
  final f = findField(l, i, fieldName);
  if (f != null) {
    var v = fieldValue(f);
    if (f.type == 'totp' && v is Map<String, Object?>) {
      if (!allowTotp) throw const PremiumRequired(totpPremiumMessage);
      v = totpNow(TotpValue.fromJson(v)).code;
    }
    if (v == null || v == '') throw RefException('field "$fieldName" is empty');
    if (f.type == 'hotp' || f.type == 'passkey') {
      throw RefException(
        'fields of type ${f.type} cannot be used in references',
        notFound: false,
      );
    }
    return (
      value: v is String ? v : jsonEncode(v),
      label: fieldLabel(l, i, f),
      field: f,
    );
  }
  final String? v = switch (fieldName.toLowerCase()) {
    'password' => itemPassword(i),
    'username' => itemUsername(l, i),
    'notes' => itemNotes(i),
    'uri' || 'url' => itemUri(i),
    'totp' => itemTotp(i) == null
        ? null
        : allowTotp
        ? totpNow(itemTotp(i)!).code
        : throw const PremiumRequired(totpPremiumMessage),
    _ => null,
  };
  if (v == null) throw RefException('no field "$fieldName"');
  return (value: v, label: fieldName.toLowerCase(), field: null);
}

/// Replaces every occurrence of each value in [secrets] (and common encodings of it) in [text]
/// with `[redacted]`. Longer values are replaced first so a value that contains another is
/// removed whole.
String redactSecrets(String text, Iterable<String> secrets) {
  final forms = <String>{};
  for (final s in secrets) {
    if (s.isEmpty) continue;
    forms.add(s);
    final b = utf8.encode(s);
    final b64 = base64.encode(b);
    final b64Url = base64Url.encode(b);
    final uriComp = Uri.encodeComponent(s);
    final uriQuery = Uri.encodeQueryComponent(s);
    forms
      ..add(b64)
      ..add(b64.replaceAll('=', ''))
      ..add(b64Url)
      ..add(b64Url.replaceAll('=', ''))
      ..add(uriComp)
      ..add(uriComp.replaceAllMapped(RegExp(r'%[0-9A-F]{2}'), (m) => m.group(0)!.toLowerCase()))
      ..add(uriQuery)
      ..add(uriQuery.replaceAllMapped(RegExp(r'%[0-9A-F]{2}'), (m) => m.group(0)!.toLowerCase()))
      ..add(jsonEncode(s).substring(1, jsonEncode(s).length - 1));
    final hex = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    forms
      ..add(hex)
      ..add(hex.toUpperCase());
  }
  final sorted = forms.where((f) => f.isNotEmpty).toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  var out = text;
  for (final f in sorted) {
    out = out.replaceAll(f, '[redacted]');
  }
  return out;
}
