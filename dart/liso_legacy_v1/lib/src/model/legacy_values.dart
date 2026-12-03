import 'dart:convert';

import 'legacy_models.dart';

/// Typed interpretation of a v1 field's stored data. The raw strings stay on
/// [LegacyField]; these are parsed views with no information loss.
sealed class LegacyFieldValue {
  const LegacyFieldValue();

  static LegacyFieldValue interpret(
    LegacyFieldType type, {
    required String? rawValue,
    required String? label,
    required List<LegacyChoice>? choices,
    required Map<String, Object?>? extra,
  }) {
    final raw = rawValue ?? '';
    switch (type) {
      case LegacyFieldType.section:
        // v1 `sectionLabel`: label if set, else the value (older builds).
        return LegacySectionValue(
            (label != null && label.isNotEmpty) ? label : raw);
      case LegacyFieldType.divider:
      case LegacyFieldType.spacer:
        return LegacyLayoutValue(type);
      case LegacyFieldType.mnemonicSeed:
        return LegacySeedValue(raw);
      case LegacyFieldType.textField:
      case LegacyFieldType.textArea:
      case LegacyFieldType.phone:
      case LegacyFieldType.email:
      case LegacyFieldType.url:
      case LegacyFieldType.password:
      case LegacyFieldType.totp:
      case LegacyFieldType.pin:
      case LegacyFieldType.passport:
        return LegacyTextValue(type, raw);
      case LegacyFieldType.richText:
        return LegacyRichTextValue.parse(raw);
      case LegacyFieldType.address:
        return LegacyAddressValue.fromExtra(extra);
      case LegacyFieldType.date:
        return LegacyDateValue.parse(raw);
      case LegacyFieldType.time:
      case LegacyFieldType.datetime:
      case LegacyFieldType.coordinates:
        return LegacyUnstoredValue(type, raw);
      case LegacyFieldType.choices:
        return LegacyChoicesValue(raw, choices ?? const []);
      case LegacyFieldType.tags:
        return LegacyTagsValue(raw);
      case LegacyFieldType.number:
        return LegacyNumberValue(raw, num.tryParse(raw.trim()));
      case LegacyFieldType.toggle:
        return LegacyToggleValue(
            raw, raw == 'true' ? true : (raw == 'false' ? false : null));
      case LegacyFieldType.slider:
        return LegacySliderValue(
          raw,
          double.tryParse(raw.trim()),
          min: double.tryParse('${extra?['min'] ?? ''}'),
          max: double.tryParse('${extra?['max'] ?? ''}'),
        );
      case LegacyFieldType.unknown:
        return LegacyUnknownValue(raw);
    }
  }
}

/// A section header.
final class LegacySectionValue extends LegacyFieldValue {
  const LegacySectionValue(this.title);

  final String title;
}

/// divider / spacer: layout only, no data.
final class LegacyLayoutValue extends LegacyFieldValue {
  const LegacyLayoutValue(this.type);

  final LegacyFieldType type;
}

/// mnemonicSeed: a space-separated phrase.
final class LegacySeedValue extends LegacyFieldValue {
  const LegacySeedValue(this.phrase);

  final String phrase;

  List<String> get words =>
      phrase.trim().isEmpty ? const [] : phrase.trim().split(RegExp(r'\s+'));

  @override
  String toString() => 'LegacySeedValue(<${words.length} words>)';
}

/// Plain text kinds: textField, textArea, phone, email, url, password, totp,
/// pin, passport.
final class LegacyTextValue extends LegacyFieldValue {
  const LegacyTextValue(this.type, this.text);

  final LegacyFieldType type;
  final String text;

  bool get isSecret =>
      type == LegacyFieldType.password ||
      type == LegacyFieldType.totp ||
      type == LegacyFieldType.pin;

  @override
  String toString() => 'LegacyTextValue(${type.name})';
}

/// richText: a JSON-encoded Quill Delta (`[{"insert": ...}, ...]`).
final class LegacyRichTextValue extends LegacyFieldValue {
  const LegacyRichTextValue(this.deltaJson, this.ops);

  factory LegacyRichTextValue.parse(String raw) {
    if (raw.isEmpty) return const LegacyRichTextValue('', []);
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return LegacyRichTextValue(raw, [
          for (final op in decoded)
            if (op is Map) op.cast<String, Object?>(),
        ]);
      }
    } on FormatException {
      // fall through
    }
    return LegacyRichTextValue(raw, null);
  }

  /// The stored string, verbatim.
  final String deltaJson;

  /// Parsed ops, or null if [deltaJson] is not a valid Delta.
  final List<Map<String, Object?>>? ops;

  bool get isValidDelta => ops != null;

  /// Text content with formatting dropped (string inserts concatenated).
  String get plainText {
    final o = ops;
    if (o == null) return deltaJson;
    return o.map((op) => op['insert']).whereType<String>().join();
  }
}

/// address: parts live in `data.extra`, not in `data.value`.
final class LegacyAddressValue extends LegacyFieldValue {
  const LegacyAddressValue({
    required this.street1,
    required this.street2,
    required this.city,
    required this.state,
    required this.zip,
    required this.country,
  });

  factory LegacyAddressValue.fromExtra(Map<String, Object?>? extra) {
    String s(String k) => extra?[k]?.toString() ?? '';
    return LegacyAddressValue(
      street1: s('street1'),
      street2: s('street2'),
      city: s('city'),
      state: s('state'),
      zip: s('zip'),
      country: s('country'),
    );
  }

  final String street1;
  final String street2;
  final String city;
  final String state;
  final String zip;

  /// Country code from v1's country dropdown (e.g. `PH`).
  final String country;

  bool get isEmpty =>
      [street1, street2, city, state, zip, country].every((e) => e.isEmpty);
}

/// date: stored as `dd/MM/yyyy`.
final class LegacyDateValue extends LegacyFieldValue {
  const LegacyDateValue(this.raw, {this.year, this.month, this.day});

  factory LegacyDateValue.parse(String raw) {
    final m = RegExp(r'^\s*(\d{1,2})/(\d{1,2})/(\d{4})\s*$').firstMatch(raw);
    if (m != null) {
      final d = int.parse(m.group(1)!);
      final mo = int.parse(m.group(2)!);
      final y = int.parse(m.group(3)!);
      final check = DateTime.utc(y, mo, d);
      if (check.year == y && check.month == mo && check.day == d) {
        return LegacyDateValue(raw, year: y, month: mo, day: d);
      }
    }
    return LegacyDateValue(raw);
  }

  final String raw;
  final int? year;
  final int? month;
  final int? day;

  bool get isValid => year != null;

  /// Midnight UTC of the date, if valid.
  DateTime? get date => isValid ? DateTime.utc(year!, month!, day!) : null;

  /// `yyyy-MM-dd`, if valid.
  String? get iso => isValid
      ? '${year!.toString().padLeft(4, '0')}-${month!.toString().padLeft(2, '0')}-${day!.toString().padLeft(2, '0')}'
      : null;
}

/// time / datetime / coordinates: v1 widgets never persisted a value.
final class LegacyUnstoredValue extends LegacyFieldValue {
  const LegacyUnstoredValue(this.type, this.raw);

  final LegacyFieldType type;

  /// Normally empty; kept in case some build stored something.
  final String raw;
}

/// choices: selected value plus the option list.
final class LegacyChoicesValue extends LegacyFieldValue {
  const LegacyChoicesValue(this.selected, this.options);

  final String selected;
  final List<LegacyChoice> options;

  /// Display name of the selected option, if it is in [options].
  String? get selectedName {
    for (final c in options) {
      if (c.value == selected) return c.name;
    }
    return null;
  }
}

/// tags field: v1 kept tags on the item (`LegacyItem.tags`); the field value
/// was always empty.
final class LegacyTagsValue extends LegacyFieldValue {
  const LegacyTagsValue(this.raw);

  final String raw;
}

final class LegacyNumberValue extends LegacyFieldValue {
  const LegacyNumberValue(this.raw, this.value);

  final String raw;
  final num? value;
}

/// toggle: `"true"` / `"false"`.
final class LegacyToggleValue extends LegacyFieldValue {
  const LegacyToggleValue(this.raw, this.value);

  final String raw;

  /// Null if the stored string was neither `true` nor `false`.
  final bool? value;
}

/// slider: a double as a string (may be `"30.0"`), min/max in `extra`.
final class LegacySliderValue extends LegacyFieldValue {
  const LegacySliderValue(this.raw, this.value, {this.min, this.max});

  final String raw;
  final double? value;
  final double? min;
  final double? max;
}

/// A field type string not in the 24 known types.
final class LegacyUnknownValue extends LegacyFieldValue {
  const LegacyUnknownValue(this.raw);

  final String raw;
}
