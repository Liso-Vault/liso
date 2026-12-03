// SPDX-License-Identifier: Apache-2.0
import 'dart:math' as math;

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';

/// A generated secret with its strength in bits (log2 of the number of equally likely outputs).
class GeneratedSecret {
  const GeneratedSecret(this.value, this.entropyBits, this.mode);
  final String value;
  final double entropyBits;
  final GeneratorMode mode;

  @override
  String toString() =>
      'GeneratedSecret(${mode.wire}, ${entropyBits.toStringAsFixed(1)} bits)';
}

/// Password, passphrase and PIN rules (the fields of a `dev.liso` generator policy).
class GeneratorOptions {
  const GeneratorOptions({
    this.mode = GeneratorMode.password,
    this.length = 20,
    this.lower = true,
    this.upper = true,
    this.digits = true,
    this.symbols = true,
    this.symbolSet = '!@#\$%^&*-_=+?',
    this.excludeAmbiguous = true,
    this.minEach = 1,
    this.words = 6,
    this.separator = '-',
    this.capitalize = true,
    this.includeNumber = false,
    this.wordlist,
  });

  /// Reads a pack policy (`kind`, `length.default`, `words.default`, ...).
  factory GeneratorOptions.fromPolicy(Map<String, Object?> p) {
    int def(String k, int fallback) {
      final v = p[k];
      if (v is Map && v['default'] is num) {
        return (v['default']! as num).toInt();
      }
      if (v is num) return v.toInt();
      return fallback;
    }

    final kind = p['kind'] as String? ?? 'password';
    return GeneratorOptions(
      mode: GeneratorMode.fromJson(kind),
      length: def('length', kind == 'pin' ? 6 : 20),
      lower: p['lower'] as bool? ?? true,
      upper: p['upper'] as bool? ?? true,
      digits: p['digits'] as bool? ?? true,
      symbols: p['symbols'] as bool? ?? true,
      symbolSet: p['symbolSet'] as String? ?? '!@#\$%^&*-_=+?',
      excludeAmbiguous: p['excludeAmbiguous'] as bool? ?? true,
      minEach: (p['minEach'] as num?)?.toInt() ?? 1,
      words: def('words', 6),
      separator: p['separator'] as String? ?? '-',
      capitalize: p['capitalize'] as bool? ?? false,
      includeNumber: p['includeNumber'] as bool? ?? false,
      wordlist: p['wordlist'] as String?,
    );
  }

  final GeneratorMode mode;
  final int length;
  final bool lower;
  final bool upper;
  final bool digits;
  final bool symbols;
  final String symbolSet;
  final bool excludeAmbiguous;
  final int minEach;
  final int words;
  final String separator;
  final bool capitalize;
  final bool includeNumber;

  /// Wordlist ref (`eff-large` or `<pack>/<name>`); BIP-39 English when null or not loaded.
  final String? wordlist;

  GeneratorOptions copyWith({
    GeneratorMode? mode,
    int? length,
    bool? lower,
    bool? upper,
    bool? digits,
    bool? symbols,
    int? words,
    String? separator,
    bool? capitalize,
    bool? includeNumber,
  }) => GeneratorOptions(
    mode: mode ?? this.mode,
    length: length ?? this.length,
    lower: lower ?? this.lower,
    upper: upper ?? this.upper,
    digits: digits ?? this.digits,
    symbols: symbols ?? this.symbols,
    symbolSet: symbolSet,
    excludeAmbiguous: excludeAmbiguous,
    minEach: minEach,
    words: words ?? this.words,
    separator: separator ?? this.separator,
    capitalize: capitalize ?? this.capitalize,
    includeNumber: includeNumber ?? this.includeNumber,
    wordlist: wordlist,
  );
}

/// Uniform random integers from libsodium's CSPRNG (rejection sampling, no modulo bias).
int secureRandomInt(int maxExclusive) {
  if (maxExclusive <= 0 || maxExclusive > 0x7fffffff) {
    throw ArgumentError.value(maxExclusive, 'maxExclusive');
  }
  final limit = 0x80000000 - (0x80000000 % maxExclusive);
  for (;;) {
    final b = cr.randomBytes(4);
    final v = ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) & 0x7fffffff;
    if (v < limit) return v % maxExclusive;
  }
}

double _log2(num x) => math.log(x) / math.ln2;

/// Pure generator (no vault access).
abstract final class SecretGenerator {
  static const String _lower = 'abcdefghijklmnopqrstuvwxyz';
  static const String _upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  static const String _digits = '0123456789';
  static const String _ambiguous = 'Il1O0o';

  static String _strip(String s, bool ambiguous) =>
      ambiguous ? s.split('').where((c) => !_ambiguous.contains(c)).join() : s;

  static GeneratedSecret generate(
    GeneratorOptions o, {
    List<String>? wordlist,
  }) => switch (o.mode) {
    GeneratorMode.password => password(o),
    GeneratorMode.passphrase => passphrase(
      o,
      wordlist ?? cr.bip39EnglishWordlist,
    ),
    GeneratorMode.pin => pin(o.length),
  };

  static GeneratedSecret password(GeneratorOptions o) {
    final classes = [
      if (o.lower) _strip(_lower, o.excludeAmbiguous),
      if (o.upper) _strip(_upper, o.excludeAmbiguous),
      if (o.digits) _strip(_digits, o.excludeAmbiguous),
      if (o.symbols) _strip(o.symbolSet, o.excludeAmbiguous),
    ].where((c) => c.isNotEmpty).toList();
    if (classes.isEmpty) {
      throw const LisoSdkException('no character classes selected');
    }
    final need = classes.length * o.minEach;
    if (o.length < math.max(need, 4) || o.length > 1024) {
      throw LisoSdkException(
        'password length must be between ${math.max(need, 4)} and 1024',
      );
    }
    final alphabet = classes.join();
    for (;;) {
      final chars = [
        for (var i = 0; i < o.length; i++)
          alphabet[secureRandomInt(alphabet.length)],
      ];
      final ok = classes.every(
        (c) => chars.where((ch) => c.contains(ch)).length >= o.minEach,
      );
      if (ok) {
        // Rejection sampling keeps outputs uniform over valid passwords; entropy is reported for
        // the full alphabet (a close upper bound).
        return GeneratedSecret(
          chars.join(),
          o.length * _log2(alphabet.length),
          GeneratorMode.password,
        );
      }
    }
  }

  static GeneratedSecret passphrase(GeneratorOptions o, List<String> wordlist) {
    if (wordlist.length < 2) throw const LisoSdkException('wordlist too small');
    if (o.words < 3 || o.words > 64) {
      throw const LisoSdkException('words must be 3-64');
    }
    final words = <String>[
      for (var i = 0; i < o.words; i++)
        wordlist[secureRandomInt(wordlist.length)],
    ];
    var bits = o.words * _log2(wordlist.length);
    if (o.capitalize) {
      for (var i = 0; i < words.length; i++) {
        final w = words[i];
        words[i] = w.isEmpty ? w : w[0].toUpperCase() + w.substring(1);
      }
    }
    if (o.includeNumber) {
      final at = secureRandomInt(words.length);
      words[at] = '${words[at]}${secureRandomInt(10)}';
      bits += _log2(10) + _log2(words.length);
    }
    return GeneratedSecret(
      words.join(o.separator),
      bits,
      GeneratorMode.passphrase,
    );
  }

  static GeneratedSecret pin(int length) {
    if (length < 4 || length > 64) {
      throw const LisoSdkException('PIN length must be 4-64');
    }
    final s = [for (var i = 0; i < length; i++) secureRandomInt(10)].join();
    return GeneratedSecret(s, length * _log2(10), GeneratorMode.pin);
  }
}

/// Generator with pack policies and wordlists, plus the synced generator history record.
class GeneratorService {
  GeneratorService(this.liso);

  final Liso liso;

  /// Generator policies from loaded packs.
  List<Map<String, Object?>> get policies => liso.packs.policies;

  List<String>? _wordlist(GeneratorOptions o) =>
      o.wordlist == null ? null : liso.packs.wordlist(o.wordlist!);

  GeneratedSecret generate([
    GeneratorOptions options = const GeneratorOptions(),
  ]) => SecretGenerator.generate(options, wordlist: _wordlist(options));

  /// Generates with a pack policy (`liso.policy.password`, `liso.policy.passphrase`, ...).
  GeneratedSecret generateWithPolicy(String policyId) {
    final p =
        liso.packs.policy(policyId) ??
        (throw LisoNotFoundException('no generator policy $policyId'));
    return generate(GeneratorOptions.fromPolicy(p));
  }

  // ------------------------------------------------------------------ history

  String get _vault => liso.personalVaultId;

  /// Generator history, newest first.
  List<GeneratorHistoryEntry> history() {
    final p = liso.engine
        .get(_vault, LisoSingletonRecordIds.generatorHistory)
        ?.payload;
    return p is GeneratorHistoryRecord ? p.entries : const [];
  }

  /// Records [secret] in the history (at most 200, newest first). [usedFor] names the item.
  Future<void> addToHistory(GeneratedSecret secret, {String? usedFor}) async {
    final now = liso.clock.nowMs();
    final entries = [
      GeneratorHistoryEntry(
        id: newUuidV7(clock: liso.clock),
        value: secret.value,
        mode: secret.mode,
        createdAt: now,
        usedFor: usedFor,
      ),
      ...history(),
    ].take(maxGeneratorHistory).toList();
    await liso.engine.put(
      _vault,
      GeneratorHistoryRecord(
        schema: LisoRecordSchemas.generatorHistory,
        entries: entries,
        updatedAt: now,
      ),
    );
  }

  Future<void> clearHistory() => liso.engine.put(
    _vault,
    GeneratorHistoryRecord(
      schema: LisoRecordSchemas.generatorHistory,
      entries: const [],
      updatedAt: liso.clock.nowMs(),
    ),
  );
}
