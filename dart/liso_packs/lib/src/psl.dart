// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'generated/shared_data.g.dart';

/// eTLD+1 from the embedded Public Suffix List (ICANN + PRIVATE sections, wildcard and
/// exception rules; same algorithm as packages/pack-formats/src/psl.ts).
abstract final class Psl {
  static final ({
    Set<String> normal,
    Set<String> wildcard,
    Set<String> exception,
  })
  _rules = () {
    final j = jsonDecode(kPslJson) as Map<String, Object?>;
    final normal = <String>{};
    final wildcard = <String>{};
    final exception = <String>{};
    for (final r in [
      ...(j['icann']! as List<Object?>).cast<String>(),
      ...(j['private']! as List<Object?>).cast<String>(),
    ]) {
      if (r.startsWith('!')) {
        exception.add(r.substring(1));
      } else if (r.startsWith('*.')) {
        wildcard.add(r.substring(2));
      } else {
        normal.add(r);
      }
    }
    return (normal: normal, wildcard: wildcard, exception: exception);
  }();

  static String _normalize(String host) {
    var h = host.trim().toLowerCase();
    if (h.endsWith('.')) h = h.substring(0, h.length - 1);
    return h;
  }

  /// Number of labels in the public suffix of [labels] (PSL algorithm; default rule `*`).
  static int _suffixLength(List<String> labels) {
    final n = labels.length;
    for (var i = 0; i < n; i++) {
      if (_rules.exception.contains(labels.sublist(i).join('.'))) {
        return n - i - 1;
      }
    }
    var best = 1;
    for (var i = 0; i < n; i++) {
      final tail = labels.sublist(i).join('.');
      if (_rules.normal.contains(tail) && n - i > best) best = n - i;
      if (i > 0 && _rules.wildcard.contains(tail) && n - i + 1 > best) {
        best = n - i + 1;
      }
    }
    return best;
  }

  /// The public suffix of [host].
  static String publicSuffix(String host) {
    final labels = _normalize(host).split('.');
    final len = _suffixLength(labels);
    return labels
        .sublist(labels.length - (len > labels.length ? labels.length : len))
        .join('.');
  }

  static final RegExp _numericLabel = RegExp(r'^(?:0x[0-9a-f]*|[0-9]+)$');

  /// True for an IP address literal in any form a URL parser accepts: IPv6 (bracketed or not,
  /// with or without a port), anything with a port, and every host whose last label is a number
  /// (WHATWG "ends in a number": `192.168.1.1`, `127.1`, `0x7f000001`). Such hosts have no
  /// registrable domain.
  static bool isIpLiteral(String host) {
    final h = _normalize(host);
    if (h.startsWith('[') || h.contains(':')) return true;
    final labels = h.split('.');
    return _numericLabel.hasMatch(labels.last);
  }

  /// The registrable domain (eTLD+1), or null when [host] is itself a public suffix or an IP
  /// address ([isIpLiteral]); IP hosts only ever match themselves exactly.
  static String? registrableDomain(String host) {
    final h = _normalize(host);
    if (h.isEmpty || h.split('.').any((l) => l.isEmpty)) return null;
    if (isIpLiteral(h)) return null;
    final labels = h.split('.');
    final len = _suffixLength(labels);
    if (labels.length <= len) return null;
    return labels.sublist(labels.length - len - 1).join('.');
  }

  static final RegExp _https = RegExp(
    r'^https:\/\/([a-z0-9.-]+)(:[0-9]{1,5})?(\/.*)?$',
    caseSensitive: false,
  );

  /// Host of an https URL, or null.
  static String? httpsHost(String url) =>
      _https.firstMatch(url)?.group(1)?.toLowerCase();

  static final RegExp _anyUrl = RegExp(
    r'^[a-z][a-z0-9+.-]*:\/\/(?:[^@\/?#]*@)?(\[[^\]]*\]|[^:\/?#]+)',
    caseSensitive: false,
  );

  /// Host of any `scheme://` URL (or of a bare `host/path`), lowercased, or null.
  static String? hostOf(String url) {
    final u = url.trim();
    final m = _anyUrl.firstMatch(u);
    if (m != null) return m.group(1)!.toLowerCase();
    final bare = RegExp(
      r'^([a-z0-9.-]+\.[a-z]{2,})(?::\d+)?(?:[\/?#]|$)',
      caseSensitive: false,
    ).firstMatch(u);
    return bare?.group(1)?.toLowerCase();
  }
}
