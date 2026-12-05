// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'package:liso_sdk/liso_sdk.dart';

import 'io.dart';
import 'plan.dart';

/// Stable process exit codes (documented in README.md).
abstract final class ExitCodes {
  static const int ok = 0;
  static const int error = 1;
  static const int usage = 2;
  static const int notLoggedIn = 3;
  static const int locked = 4;
  static const int notFound = 5;
  static const int authFailed = 6;
  static const int network = 7;
  static const int denied = 8;
  static const int ambiguous = 9;
  static const int conflict = 10;
}

/// An error with an exit code and a message that never contains secret values.
class CliException implements Exception {
  const CliException(this.exitCode, this.message, {this.details});

  final int exitCode;
  final String message;

  /// Extra machine-readable data for `--json` (for example candidate items).
  final Object? details;

  @override
  String toString() => 'CliException($exitCode): $message';
}

/// Maps SDK and other errors to [CliException]. Unknown errors keep only their type unless
/// `LISO_DEBUG=1`, so a stray `toString()` cannot leak data.
CliException mapError(Object e, {bool debug = false}) {
  return switch (e) {
    CliException() => e,
    PremiumRequired(:final message) => CliException(ExitCodes.denied, message),
    LisoLockedException() => const CliException(
      ExitCodes.locked,
      'vault is locked: run `liso unlock` and set LISO_SESSION',
    ),
    LisoAuthException(:final message) => CliException(ExitCodes.authFailed, message),
    LisoNotFoundException(:final message) => CliException(ExitCodes.notFound, message),
    LisoNetworkException(:final message) => CliException(ExitCodes.network, 'network error: $message'),
    LisoDeviceRevokedException(:final message) => CliException(ExitCodes.notLoggedIn, message),
    LisoApiException(wireCode: 'account_moved') => const CliException(
      ExitCodes.conflict,
      'this account moved to another server: run `liso account follow` to switch this device',
    ),
    LisoApiException(:final status, :final wireCode, :final message) => CliException(
      status == 409 ? ExitCodes.conflict : ExitCodes.network,
      'server error ($status $wireCode): $message',
    ),
    LisoUnsupportedException(:final message) => CliException(ExitCodes.error, message),
    LisoLegacyDataClearedException(:final message) => CliException(ExitCodes.notLoggedIn, message),
    LisoStateException(:final message) => CliException(ExitCodes.error, message),
    LisoSecurityException(:final message) => CliException(ExitCodes.error, 'security check failed: $message'),
    LisoSdkException(:final message) => CliException(ExitCodes.error, message),
    FormatException(:final message) => CliException(ExitCodes.usage, 'invalid input: $message'),
    _ => CliException(
      ExitCodes.error,
      debug ? 'unexpected error: $e' : 'unexpected error (${e.runtimeType}); set LISO_DEBUG=1 for details',
    ),
  };
}

/// Human or JSON output for one command run.
///
/// - `--json`: JSON (indented on a terminal or with `--pretty`, else one line).
/// - `--raw`: only the value for single-value commands (`get password`, `generate`, `encode`,
///   `create` prints the new id, ...), else compact JSON. Never descriptive text.
/// - `--pretty`: indented JSON.
class Printer {
  Printer(this.io, {required this.json, this.quiet = false, this.raw = false, this.pretty = false});

  final CliIo io;
  final bool json;
  final bool quiet;
  final bool raw;
  final bool pretty;

  /// Prints [value] as JSON (always, also in human mode for JSON-only commands).
  void printJson(Object? value) => io.out.writeln(
    pretty || (!raw && io.stdoutIsTerminal) ? const JsonEncoder.withIndent('  ').convert(value) : jsonEncode(value),
  );

  /// Human text to stdout (suppressed with --json, --raw or --quiet).
  void say(String text) {
    if (!json && !raw && !quiet) io.out.writeln(text);
  }

  /// Status and hints to stderr (suppressed with --quiet).
  void note(String text) {
    if (!quiet) io.err.writeln(text);
  }

  /// [data] as JSON in --json mode, [rawValue] (or compact JSON) in --raw mode, else [human].
  void result(Object? data, void Function() human, {Object? rawValue}) {
    if (raw) {
      if (rawValue != null) {
        io.out.writeln(rawValue is String ? rawValue : jsonEncode(rawValue));
      } else {
        printJson(data);
      }
    } else if (json) {
      printJson(data);
    } else {
      human();
    }
  }

  void table(List<String> headers, List<List<String>> rows) {
    if (rows.isEmpty) {
      say('(none)');
      return;
    }
    final w = [for (var i = 0; i < headers.length; i++) headers[i].length];
    String clip(String s) {
      final one = s.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ');
      return one.length > 60 ? '${one.substring(0, 57)}...' : one;
    }

    final cells = [
      for (final r in rows) [for (final c in r) clip(c)],
    ];
    for (final r in cells) {
      for (var i = 0; i < r.length && i < w.length; i++) {
        if (r[i].length > w[i]) w[i] = r[i].length;
      }
    }
    String line(List<String> r) => [
      for (var i = 0; i < r.length; i++) i == r.length - 1 ? r[i] : r[i].padRight(w[i]),
    ].join('  ');
    io.out.writeln(line(headers));
    io.out.writeln(line([for (final x in w) '-' * x]));
    for (final r in cells) {
      io.out.writeln(line(r));
    }
  }
}

/// Removes terminal control characters, bidi marks and overrides, and zero-width or invisible
/// format characters from untrusted text (item titles, pack summaries). Unicode line breaks
/// (U+0085, U+2028, U+2029) count as newlines. Newlines and tabs are removed too unless
/// [multiline] is set.
String sanitizeText(String s, {int max = 200, bool multiline = false}) {
  var t = s
      .replaceAll(RegExp('[\\u0085\\u2028\\u2029]'), '\n')
      .replaceAll(
        RegExp('[\\x00-\\x08\\x0b-\\x1f\\x7f-\\x9f\\u061c\\u200b-\\u200f\\u202a-\\u202e\\u2060-\\u2065\\u2066-\\u2069\\ufeff]'),
        '',
      );
  if (!multiline) t = t.replaceAll(RegExp('[\\t\\n]+'), ' ');
  return t.length > max ? '${t.substring(0, max)}...' : t;
}
