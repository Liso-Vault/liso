// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_crypto/liso_crypto.dart';
import 'package:liso_sdk/liso_sdk.dart';

final _words = bip39EnglishWordlist.toSet();
final _word = RegExp(r'[A-Za-z]+');
final _secretPattern = RegExp(
  r'\b(?:ls1|la1)[a-zA-Z0-9_-]{12,}\b|-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----|otpauth(?:-migration)?://|\b(?:sk|ghp|github_pat|xox[baprs])[-_][a-zA-Z0-9_-]{12,}|\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b',
  caseSensitive: false,
);

bool containsSecret(String text, {Iterable<String> known = const []}) {
  if (_secretPattern.hasMatch(text)) return true;
  var run = 0;
  var end = 0;
  for (final word in _word.allMatches(text)) {
    if (text.substring(end, word.start).contains(RegExp(r'[^\s,;]'))) run = 0;
    run = _words.contains(word[0]!.toLowerCase()) ? run + 1 : 0;
    if (run >= 12) return true;
    end = word.end;
  }
  for (final secret in known) {
    if (secret.isEmpty) continue;
    if (secret.length >= 6
        ? text.contains(secret)
        : RegExp(
            r'(?:^|\W)'
            '${RegExp.escape(secret)}'
            r'(?:\W|$)',
          ).hasMatch(text)) {
      return true;
    }
  }
  return false;
}

Iterable<String> knownVaultSecrets(Liso? liso) sync* {
  if (liso == null || !liso.isUnlocked) return;
  for (final trashed in [false, true]) {
    for (final entry in liso.items.list(trashed: trashed)) {
      for (final field in entry.item.fields) {
        if (secretFieldTypes.contains(field.type) ||
            field.toJson()['sensitive'] == true) {
          final value = fieldValue(field);
          if (value is String) yield value;
          if (value is Map && value['secret'] is String) {
            yield value['secret'] as String;
          }
        }
      }
      for (final previous in entry.item.passwordHistory) {
        yield previous.value;
      }
    }
  }
}
