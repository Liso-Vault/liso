import 'dart:convert';

import 'legacy_values.dart';

export 'legacy_values.dart';

/// The 24 v1 field types (`LisoFieldType`), plus [unknown] for anything else.
enum LegacyFieldType {
  section,
  mnemonicSeed,
  textField,
  textArea,
  richText,
  address,
  date,
  time,
  datetime,
  phone,
  email,
  url,
  password,
  totp,
  pin,
  choices,
  coordinates,
  divider,
  spacer,
  tags,
  number,
  passport,
  toggle,
  slider,
  unknown;

  static LegacyFieldType parse(String raw) {
    for (final t in values) {
      if (t != unknown && t.name == raw) return t;
    }
    return unknown;
  }
}

/// Built-in v1 groups and categories. These were defined in code, so Hive
/// boxes and `vault.liso` contain only *custom* groups and categories.
abstract final class LegacyBuiltins {
  static const groupIds = ['personal', 'work', 'family', 'others', 'secrets'];

  static const categoryIds = [
    'cryptoWallet',
    'login',
    'password',
    'email',
    'otp',
    'note',
    'insurance',
    'healthInsurance',
    'cashCard',
    'bankAccount',
    'identity',
    'passport',
    'medicalRecord',
    'driversLicense',
    'wirelessRouter',
    'softwareLicense',
    'membership',
    'outdoorLicense',
    'rewardsProgram',
    'socialSecurity',
    'apiCredential',
    'database',
    'server',
    'encryption',
    'custom',
  ];

  /// Identifier of the reserved master-seed item (its title was localized).
  static const seedItemIdentifier = 'seed';
}

class LegacyDevice {
  const LegacyDevice({
    required this.id,
    required this.name,
    required this.model,
    required this.platform,
    required this.osVersion,
    required this.info,
  });

  final String id;
  final String? name;
  final String model;
  final String platform;
  final String osVersion;
  final Map<String, Object?>? info;

  Map<String, Object?> toV1Json() => {
        'id': id,
        'name': name,
        'model': model,
        'platform': platform,
        'osVersion': osVersion,
        'info': info,
      };
}

class LegacyAppInfo {
  const LegacyAppInfo({
    required this.appName,
    required this.packageName,
    required this.version,
    required this.buildNumber,
  });

  final String appName;
  final String packageName;
  final String version;
  final String buildNumber;

  Map<String, Object?> toV1Json() => {
        'appName': appName,
        'packageName': packageName,
        'version': version,
        'buildNumber': buildNumber,
      };
}

/// `HiveMetadata` (typeId 220). Times are normalized to UTC.
class LegacyMetadata {
  const LegacyMetadata({
    required this.device,
    required this.app,
    required this.createdTime,
    required this.updatedTime,
  });

  final LegacyDevice device;
  final LegacyAppInfo app;
  final DateTime createdTime;
  final DateTime updatedTime;

  Map<String, Object?> toV1Json() => {
        'device': device.toV1Json(),
        'app': app.toV1Json(),
        'createdTime': createdTime.toIso8601String(),
        'updatedTime': updatedTime.toIso8601String(),
      };
}

class LegacyChoice {
  const LegacyChoice({required this.name, required this.value});

  final String name;
  final String value;

  Map<String, Object?> toV1Json() => {'name': name, 'value': value};
}

/// A v1 field (`HiveLisoField` + `HiveLisoFieldData`), with the raw stored
/// data kept verbatim and a typed interpretation in [value].
class LegacyField {
  LegacyField({
    required this.identifier,
    required this.rawType,
    required this.reserved,
    required this.required,
    required this.readOnly,
    required this.label,
    required this.hint,
    required this.rawValue,
    required this.choices,
    required this.extra,
  })  : type = LegacyFieldType.parse(rawType),
        value = LegacyFieldValue.interpret(
          LegacyFieldType.parse(rawType),
          rawValue: rawValue,
          label: label,
          choices: choices,
          extra: extra,
        );

  final String identifier;

  /// The stored `type` string.
  final String rawType;
  final LegacyFieldType type;
  final bool reserved;
  final bool required;
  final bool readOnly;
  final String? label;
  final String? hint;

  /// The stored `data.value` string, untouched.
  final String? rawValue;
  final List<LegacyChoice>? choices;

  /// The stored `data.extra` map (address parts, slider min/max, ...).
  final Map<String, Object?>? extra;

  /// Typed interpretation of the stored data (see PLAN §8.1 value formats).
  final LegacyFieldValue value;

  Map<String, Object?> toV1Json() => {
        'identifier': identifier,
        'type': rawType,
        'reserved': reserved,
        'required': required,
        'read_only': readOnly,
        'data': {
          'label': label,
          'hint': hint,
          'value': rawValue,
          'choices': choices?.map((c) => c.toV1Json()).toList(),
          'extra': extra,
        },
      };

  @override
  String toString() => 'LegacyField($identifier: $rawType)';
}

/// An S3 ETag attachment reference as v1 stored it (quotes included).
class LegacyAttachmentRef {
  const LegacyAttachmentRef(this.rawEtag);

  /// Exactly as stored, e.g. `"9b2cf535f27731c974343645a3985328"`.
  final String rawEtag;

  /// Without surrounding quotes, lowercase: the value to compare with an S3
  /// listing's ETag.
  String get etag {
    var e = rawEtag.trim();
    if (e.startsWith('W/')) e = e.substring(2);
    if (e.length >= 2 && e.startsWith('"') && e.endsWith('"')) {
      e = e.substring(1, e.length - 1);
    }
    return e.toLowerCase();
  }

  /// Multipart uploads have `-<partCount>` and are not an MD5 of the content.
  bool get isMultipart => etag.contains('-');

  @override
  bool operator ==(Object other) =>
      other is LegacyAttachmentRef && other.etag == etag;

  @override
  int get hashCode => etag.hashCode;

  @override
  String toString() => 'LegacyAttachmentRef($rawEtag)';
}

/// OTP settings of a v1 `otp` category item.
class LegacyOtpConfig {
  const LegacyOtpConfig({
    required this.secret,
    required this.interval,
    required this.digits,
    required this.algorithm,
    required this.google,
  });

  final String secret;

  /// Seconds (slider value, may have been stored as `"30.0"`).
  final int interval;
  final int digits;

  /// `sha1`, `sha256` or `sha512`.
  final String algorithm;
  final bool google;

  @override
  String toString() =>
      'LegacyOtpConfig(interval: $interval, digits: $digits, algorithm: $algorithm)';
}

/// A v1 item (`HiveLisoItem`, typeId 0).
class LegacyItem {
  LegacyItem({
    required this.identifier,
    required this.groupId,
    required this.category,
    required this.title,
    required this.iconUrl,
    required this.fields,
    required this.favorite,
    required this.protected,
    required this.trashed,
    required this.deleted,
    required this.reserved,
    required this.hidden,
    required this.tags,
    required this.sharedVaultIds,
    required this.attachments,
    required this.metadata,
    required this.appIds,
    required this.uris,
    this.legacyDomainCount = 0,
  });

  final String identifier;
  final String groupId;
  final String category;
  final String title;
  final String iconUrl;
  final List<LegacyField> fields;
  final bool favorite;
  final bool protected;

  /// In the trash (v1 auto-purged after 30 days).
  final bool trashed;

  /// Soft-deleted ("hideleted"): hidden everywhere but still stored.
  final bool deleted;
  final bool reserved;

  /// Never used by v1 UI.
  final bool hidden;
  final List<String> tags;

  /// Shared vaults were removed in v1 1.0.0; kept for reference only.
  final List<String> sharedVaultIds;
  final List<LegacyAttachmentRef> attachments;
  final LegacyMetadata metadata;

  /// Null when the field was absent (pre-Aug-2022 builds or JSON `null`).
  final List<String>? appIds;
  final List<String>? uris;

  /// Aug 2022 builds stored a `List<HiveDomain>` (typeId 31, no data) in
  /// field 16; this is its length. Always 0 for JSON sources.
  final int legacyDomainCount;

  bool get isSeedItem => identifier == LegacyBuiltins.seedItemIdentifier;

  LegacyField? field(String identifier) {
    for (final f in fields) {
      if (f.identifier == identifier) return f;
    }
    return null;
  }

  /// OTP settings when [category] is `otp`, else null.
  LegacyOtpConfig? get otpConfig {
    if (category != 'otp') return null;
    final secret = field('secret')?.rawValue ?? '';
    int sliderInt(String id, int fallback) {
      final v = field(id)?.value;
      if (v is LegacySliderValue && v.value != null) return v.value!.round();
      return fallback;
    }

    final algo = field('algorithm')?.rawValue;
    final google = field('google')?.value;
    return LegacyOtpConfig(
      secret: secret,
      interval: sliderInt('interval', 30),
      digits: sliderInt('length', 6),
      algorithm: (algo == null || algo.isEmpty) ? 'sha1' : algo,
      google: google is LegacyToggleValue ? (google.value ?? true) : true,
    );
  }

  /// Reproduces v1 `HiveLisoItem.toJson()` (snake_case).
  Map<String, Object?> toV1Json() => {
        'identifier': identifier,
        'group_id': groupId,
        'category': category,
        'icon_url': iconUrl,
        'title': title,
        'fields': fields.map((f) => f.toV1Json()).toList(),
        'favorite': favorite,
        'protected': protected,
        'trashed': trashed,
        'deleted': deleted,
        'reserved': reserved,
        'hidden': hidden,
        'tags': tags,
        'shared_vault_ids': sharedVaultIds,
        'attachments': attachments.map((a) => a.rawEtag).toList(),
        'metadata': metadata.toV1Json(),
        'uris': uris ?? const <String>[],
        'app_ids': appIds ?? const <String>[],
      };

  @override
  String toString() => 'LegacyItem($identifier, $category, ${fields.length} fields)';
}

/// A custom v1 group (`HiveLisoGroup`, typeId 10).
class LegacyGroup {
  const LegacyGroup({
    required this.id,
    required this.iconUrl,
    required this.name,
    required this.description,
    required this.reserved,
    required this.deleted,
    required this.metadata,
  });

  final String id;
  final String iconUrl;
  final String name;
  final String description;
  final bool reserved;
  final bool deleted;
  final LegacyMetadata? metadata;

  bool get isBuiltin => LegacyBuiltins.groupIds.contains(id);

  Map<String, Object?> toV1Json() => {
        'id': id,
        'icon_url': iconUrl,
        'name': name,
        'description': description,
        'reserved': reserved,
        'deleted': deleted,
        'metadata': metadata?.toV1Json(),
      };
}

/// A custom v1 category / template (`HiveLisoCategory`, typeId 11).
class LegacyCategory {
  const LegacyCategory({
    required this.id,
    required this.iconUrl,
    required this.name,
    required this.description,
    required this.significant,
    required this.fields,
    required this.reserved,
    required this.deleted,
    required this.metadata,
  });

  final String id;
  final String iconUrl;
  final String name;
  final String description;

  /// Identifier of the field shown as the item subtitle.
  final String significant;
  final List<LegacyField> fields;
  final bool reserved;
  final bool deleted;
  final LegacyMetadata? metadata;

  bool get isBuiltin => LegacyBuiltins.categoryIds.contains(id);

  Map<String, Object?> toV1Json() => {
        'id': id,
        'icon_url': iconUrl,
        'name': name,
        'description': description,
        'significant': significant,
        'fields': fields.map((f) => f.toV1Json()).toList(),
        'reserved': reserved,
        'deleted': deleted,
        'metadata': metadata?.toV1Json(),
      };
}

/// Where a [LegacyVault] came from.
enum LegacySource { hiveBoxes, lisoFile, plainJson }

/// One problem found while importing. Never contains secrets.
class LegacyImportIssue {
  const LegacyImportIssue({
    required this.box,
    required this.reason,
    this.key,
    this.typeId,
    this.offset,
  });

  /// Box name (`items`, `groups`, `categories`) or `json`.
  final String box;
  final Object? key;
  final int? typeId;
  final int? offset;
  final String reason;

  @override
  String toString() =>
      'LegacyImportIssue($box key=$key typeId=$typeId offset=$offset: $reason)';
}

class LegacyImportReport {
  const LegacyImportReport({
    this.unreadable = const [],
    this.corruptTails = const {},
    this.discardedPersistenceKeys = 0,
  });

  /// Entries that could not be decoded or mapped (unknown type IDs,
  /// pre-2022-05-28 layouts, corrupt frames, malformed JSON items).
  final List<LegacyImportIssue> unreadable;

  /// Box name → byte offset from which frames failed their CRC.
  final Map<String, int> corruptTails;

  /// Number of keys in the vault JSON `persistence` map that were dropped.
  final int discardedPersistenceKeys;

  bool get isClean => unreadable.isEmpty && corruptTails.isEmpty;
}

/// A decoded v1 vault. The `persistence` map is never carried over.
class LegacyVault {
  const LegacyVault({
    required this.source,
    required this.groups,
    required this.categories,
    required this.items,
    required this.report,
    this.version,
    this.metadata,
  });

  final LegacySource source;

  /// Custom groups only (see [LegacyBuiltins.groupIds]).
  final List<LegacyGroup> groups;

  /// Custom categories only (see [LegacyBuiltins.categoryIds]).
  final List<LegacyCategory> categories;
  final List<LegacyItem> items;

  /// `version` from vault JSON (1). Null for Hive sources.
  final int? version;

  /// Vault-level metadata from vault JSON. Null for Hive sources.
  final LegacyMetadata? metadata;
  final LegacyImportReport report;

  /// The reserved master-seed item, if present.
  LegacyItem? get seedItem {
    for (final i in items) {
      if (i.isSeedItem) return i;
    }
    return null;
  }

  /// Distinct attachment references across all items.
  Set<LegacyAttachmentRef> get attachmentRefs =>
      {for (final i in items) ...i.attachments};

  /// v1-shaped JSON without `persistence` (for debugging and `legacy` blobs).
  Map<String, Object?> toV1Json() => {
        'groups': groups.map((g) => g.toV1Json()).toList(),
        'categories': categories.map((c) => c.toV1Json()).toList(),
        'items': items.map((i) => i.toV1Json()).toList(),
        'version': version,
        'metadata': metadata?.toV1Json(),
      };

  String toV1JsonString() => jsonEncode(toV1Json());
}
