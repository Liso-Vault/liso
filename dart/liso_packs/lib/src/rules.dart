// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'generated/shared_data.g.dart';

/// The shared rule data from `packages/pack-formats/data/rules.json` (same values as pack-check).
class PackRules {
  PackRules._(this._json);

  static final PackRules instance = PackRules._(
    jsonDecode(kRulesJson) as Map<String, Object?>,
  );

  final Map<String, Object?> _json;

  Map<String, Object?> get _limits => _json['limits']! as Map<String, Object?>;
  int _limit(String k) => _limits[k]! as int;

  int get maxFiles => _limit('maxFiles');
  int get maxBytes => _limit('maxBytes');
  int get maxFileBytes => _limit('maxFileBytes');
  int get maxWordlistBytes => _limit('maxWordlistBytes');
  int get maxSvgBytes => _limit('maxSvgBytes');
  int get maxRegexLength => _limit('maxRegexLength');
  int get maxPredicateDepth => _limit('maxPredicateDepth');
  int get maxPredicateNodes => _limit('maxPredicateNodes');
  int get minWordlistWords => _limit('minWordlistWords');

  String get reservedPackIdPrefix => _json['reservedPackIdPrefix']! as String;
  String get reservedItemIdPrefix => _json['reservedItemIdPrefix']! as String;

  List<String> _strings(String k) =>
      (_json[k]! as List<Object?>).cast<String>().toList(growable: false);

  late final List<String> topLevelAllowed = _strings('topLevelAllowed');
  late final List<String> topLevelDirsAllowed = _strings('topLevelDirsAllowed');
  late final Set<String> blockedEnv = _strings('blockedEnv').toSet();
  late final List<String> blockedEnvPrefixes = _strings('blockedEnvPrefixes');
  late final List<String> transforms = _strings('transforms');
  late final List<String> transformsWithArg = _strings('transformsWithArg');
  late final List<String> secretScanSkipKeys = _strings('secretScanSkipKeys');

  /// Kind folder (relative to `dev.liso/`) to allowed file extensions.
  late final Map<String, List<String>> kindDirs = {
    for (final e in (_json['kindDirs']! as Map<String, Object?>).entries)
      e.key: ((e.value! as Map<String, Object?>)['ext']! as List<Object?>)
          .cast<String>(),
  };

  Map<String, Object?> get _svg => _json['svg']! as Map<String, Object?>;
  late final Set<String> svgElements = (_svg['elements']! as List<Object?>)
      .cast<String>()
      .toSet();
  late final Set<String> svgAttributes = (_svg['attributes']! as List<Object?>)
      .cast<String>()
      .toSet();
  late final Set<String> svgDropWithContent =
      (_svg['dropWithContent']! as List<Object?>).cast<String>().toSet();

  /// (code, pattern) pairs for the secret scanner.
  late final List<(String, RegExp)> secretPatterns = [
    for (final p
        in (_json['secretPatterns']! as List<Object?>)
            .cast<Map<String, Object?>>())
      (p['code']! as String, RegExp(p['pattern']! as String)),
  ];

  Map<String, Object?> get _entropy =>
      _json['entropy']! as Map<String, Object?>;
  int get entropyMinLength => _entropy['minLength']! as int;
  double get entropyMinBits => (_entropy['minBits']! as num).toDouble();
  late final RegExp entropyCharset = RegExp(_entropy['charset']! as String);
  int get hexMinLength => _entropy['hexMinLength']! as int;

  Map<String, Object?> get _contrast =>
      _json['contrast']! as Map<String, Object?>;
  double get minTextContrast => (_contrast['minText']! as num).toDouble();
  double get minLargeContrast => (_contrast['minLarge']! as num).toDouble();
}
