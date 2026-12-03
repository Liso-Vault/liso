// SPDX-License-Identifier: Apache-2.0

/// The 24 Liso v1 field types, kept with their v1 names (docs/PLAN.md §8.1).
const List<String> kV1FieldTypes = [
  'section',
  'mnemonicSeed',
  'textField',
  'textArea',
  'richText',
  'address',
  'date',
  'time',
  'datetime',
  'phone',
  'email',
  'url',
  'password',
  'totp',
  'pin',
  'choices',
  'coordinates',
  'divider',
  'spacer',
  'tags',
  'number',
  'passport',
  'toggle',
  'slider',
];

/// Field types added in v2.
const List<String> kV2FieldTypes = [
  'passkey',
  'sshKey',
  'file',
  'hotp',
  'cardNumber',
  'monthYear',
  'secretText',
];

/// Layout-only types: no value, no key.
const Set<String> kLayoutFieldTypes = {'section', 'divider', 'spacer'};

/// Types masked by default.
const Set<String> kSensitiveFieldTypes = {
  'mnemonicSeed',
  'password',
  'totp',
  'pin',
  'passkey',
  'sshKey',
  'hotp',
  'cardNumber',
  'secretText',
};

class TemplateChoice {
  const TemplateChoice(this.label, this.value);
  final String label;
  final String value;
}

class TemplateField {
  TemplateField.fromJson(Map<String, Object?> j)
    : key = j['key'] as String?,
      type = j['type']! as String,
      label = j['label'] as String?,
      hint = j['hint'] as String?,
      required = j['required'] == true,
      sensitive =
          j['sensitive'] as bool? ?? kSensitiveFieldTypes.contains(j['type']),
      masked =
          j['masked'] as bool? ??
          (j['sensitive'] as bool? ?? kSensitiveFieldTypes.contains(j['type'])),
      copyable = j['copyable'] == true,
      defaultValue = j['default'] as String?,
      choices = [
        for (final c
            in (j['choices'] as List<Object?>? ?? const [])
                .cast<Map<String, Object?>>())
          TemplateChoice(c['label']! as String, c['value']! as String),
      ],
      min = j['min'] as num?,
      max = j['max'] as num?,
      step = j['step'] as num?,
      validationPattern =
          (j['validation'] as Map<String, Object?>?)?['pattern'] as String?,
      validationMessage =
          (j['validation'] as Map<String, Object?>?)?['message'] as String?,
      generator = j['generator'] as String?,
      autofill = j['autofill'] as String?,
      legacyIdentifier =
          (j['legacy'] as Map<String, Object?>?)?['identifier'] as String?;

  final String? key;
  final String type;
  final String? label;
  final String? hint;
  final bool required;
  final bool sensitive;
  final bool masked;
  final bool copyable;
  final String? defaultValue;
  final List<TemplateChoice> choices;
  final num? min;
  final num? max;
  final num? step;
  final String? validationPattern;
  final String? validationMessage;

  /// Generator policy id (e.g. `liso.policy.password`).
  final String? generator;

  /// Autofill role hint (`username`, `password`, `cardNumber`...).
  final String? autofill;

  /// The Liso v1 `identifier` this field had (for migration).
  final String? legacyIdentifier;

  bool get isLayout => kLayoutFieldTypes.contains(type);

  /// Whether [value] passes the field's validation pattern (true when there is none).
  bool validate(String value) =>
      validationPattern == null ||
      value.isEmpty ||
      RegExp(validationPattern!).hasMatch(value);
}

class Template {
  Template.fromJson(this.json, {required this.packId})
    : id = json['id']! as String,
      version = (json['version']! as num).toInt(),
      title = json['title']! as String,
      description = json['description'] as String?,
      icon = json['icon'] as String?,
      category = json['category'] as String?,
      primaryField = json['primaryField'] as String?,
      schemaOnly = json['schemaOnly'] == true,
      legacyCategory =
          (json['legacy'] as Map<String, Object?>?)?['v1Category'] as String?,
      fields = [
        for (final f
            in (json['fields']! as List<Object?>).cast<Map<String, Object?>>())
          TemplateField.fromJson(f),
      ];

  final Map<String, Object?> json;
  final String packId;
  final String id;
  final int version;
  final String title;
  final String? description;
  final String? icon;
  final String? category;
  final String? primaryField;

  /// Items can be shown but not created yet (e.g. passkeys before native autofill).
  final bool schemaOnly;

  /// The Liso v1 category this template reproduces (`liso.v1.<category>`).
  final String? legacyCategory;
  final List<TemplateField> fields;

  /// Fields that hold values (no sections, dividers or spacers).
  Iterable<TemplateField> get valueFields => fields.where((f) => !f.isLayout);

  TemplateField? field(String key) =>
      fields.where((f) => f.key == key).firstOrNull;

  /// Field key to type, as the audit evaluator needs.
  Map<String, String> get fieldTypes => {
    for (final f in valueFields)
      if (f.key != null) f.key!: f.type,
  };

  /// The v1 template field for a v1 `identifier`, for migrating legacy items.
  TemplateField? fieldForLegacyIdentifier(String identifier) => fields
      .where((f) => f.legacyIdentifier == identifier && !f.isLayout)
      .firstOrNull;
}
