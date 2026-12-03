// SPDX-License-Identifier: Apache-2.0
import 'rules.dart';

/// Result of checking an SVG.
class SvgReport {
  const SvgReport(this.code, this.problems, [this.sanitized]);

  /// `svg.invalid`, `svg.unsafe`, or null when the file is clean.
  final String? code;
  final List<String> problems;

  /// The file rebuilt from allowed elements and attributes only (null when invalid).
  final String? sanitized;

  bool get isClean => code == null;
}

/// A strict SVG checker and sanitizer (same tokenizer and rules as pack-check's svg.ts).
///
/// [check] reports what is wrong; the validator rejects any icon that is not clean. [sanitize]
/// also returns a copy with forbidden elements (and their content) and attributes removed, for
/// rendering user-supplied icons defensively. Icons are always drawn as images, never inlined
/// into a DOM (docs/PLAN.md §7 rule 4).
abstract final class SvgSanitizer {
  static final PackRules _r = PackRules.instance;
  static final RegExp _name = RegExp(r'^[A-Za-z_][A-Za-z0-9:_.-]*');
  static final RegExp _ws = RegExp(r'^\s*');
  static final RegExp _eq = RegExp(r'^\s*=\s*');
  static final RegExp _squash = RegExp(r'[\s\x00-\x1f]+');
  static final RegExp _dangerScheme = RegExp(r'(javascript|vbscript|data):');
  static final RegExp _url = RegExp(r'url\(([^)]*)\)?');
  static final RegExp _styleDanger = RegExp(
    r'(@import|expression\(|behavior:|-moz-binding)',
  );
  static final RegExp _doctype = RegExp(
    r'<!DOCTYPE|<!ENTITY|<!\[CDATA\[',
    caseSensitive: false,
  );
  static const Map<String, String> _entities = {
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
  };

  /// Decodes the five XML entities and numeric references; null on any other entity.
  static String? decodeEntities(String s) {
    final out = StringBuffer();
    var i = 0;
    while (i < s.length) {
      final ch = s[i];
      if (ch != '&') {
        out.write(ch);
        i++;
        continue;
      }
      final end = s.indexOf(';', i);
      if (end < 0 || end - i > 10) return null;
      final ent = s.substring(i + 1, end);
      if (_entities.containsKey(ent)) {
        out.write(_entities[ent]);
      } else if (RegExp(r'^#[0-9]{1,7}$').hasMatch(ent)) {
        out.write(String.fromCharCode(int.parse(ent.substring(1)) % 0x110000));
      } else if (RegExp(r'^#x[0-9A-Fa-f]{1,6}$').hasMatch(ent)) {
        out.write(
          String.fromCharCode(
            int.parse(ent.substring(2), radix: 16) % 0x110000,
          ),
        );
      } else {
        return null;
      }
      i = end + 1;
    }
    return out.toString();
  }

  /// Problem with one decoded attribute value, or null.
  static String? attributeProblem(String name, String value) {
    final squashed = value.toLowerCase().replaceAll(_squash, '');
    if (_dangerScheme.hasMatch(squashed)) {
      return '$name holds a script or data URL';
    }
    if ((name == 'href' || name == 'xlink:href') && !squashed.startsWith('#')) {
      return '$name must point inside the file (#id)';
    }
    for (final m in _url.allMatches(squashed)) {
      var target = m.group(0)!.substring(4);
      if (target.startsWith("'") || target.startsWith('"')) {
        target = target.substring(1);
      }
      if (!target.startsWith('#')) return '$name references an external url()';
    }
    if (name == 'style' && _styleDanger.hasMatch(squashed)) {
      return 'style holds an import or expression';
    }
    return null;
  }

  static String _escapeAttr(String v) => v
      .replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;');

  /// Checks [text] without rebuilding it.
  static SvgReport check(String text) => _run(text, rebuild: false);

  /// Checks [text] and returns a sanitized copy in [SvgReport.sanitized] (null when invalid).
  static SvgReport sanitize(String text) => _run(text, rebuild: true);

  static SvgReport _run(String text, {required bool rebuild}) {
    final problems = <String>[];
    SvgReport invalid(String why) => SvgReport('svg.invalid', [why]);
    final out = StringBuffer();
    // Never rebuilt: input with DOCTYPE, ENTITY or CDATA gets no sanitized copy.
    if (_doctype.hasMatch(text)) {
      return const SvgReport('svg.unsafe', [
        'DOCTYPE, ENTITY and CDATA are not allowed',
      ]);
    }
    final stack = <String>[];
    // Depth inside a dropped element (its whole subtree is removed from the sanitized copy).
    final dropped = <bool>[];
    var dropDepth = 0;
    var sawRoot = false;
    var i = 0;
    while (i < text.length) {
      if (text.startsWith('<!--', i)) {
        final end = text.indexOf('-->', i + 4);
        if (end < 0) return invalid('unclosed comment');
        i = end + 3;
        continue;
      }
      if (text.startsWith('<?', i)) {
        final end = text.indexOf('?>', i + 2);
        if (end < 0) return invalid('unclosed processing instruction');
        final target = text
            .substring(i + 2, end)
            .trim()
            .split(RegExp(r'\s'))
            .first;
        if (target.toLowerCase() != 'xml' || sawRoot) {
          problems.add('processing instruction <?$target> is not allowed');
        }
        i = end + 2;
        continue;
      }
      if (text.startsWith('</', i)) {
        final end = text.indexOf('>', i);
        if (end < 0) return invalid('unclosed end tag');
        final name = text.substring(i + 2, end).trim().toLowerCase();
        if (stack.isEmpty || stack.removeLast() != name) {
          return invalid('unbalanced </$name>');
        }
        final wasDropped = dropped.removeLast();
        if (wasDropped) {
          dropDepth--;
        } else if (dropDepth == 0) {
          out.write('</$name>');
        }
        i = end + 1;
        continue;
      }
      if (text[i] == '<') {
        i++;
        final m = _name.firstMatch(text.substring(i));
        if (m == null) return invalid('bad tag name');
        final name = m.group(0)!.toLowerCase();
        i += m.group(0)!.length;
        if (!sawRoot) {
          if (name != 'svg') return invalid('the root element must be <svg>');
          sawRoot = true;
        } else if (stack.isEmpty) {
          return invalid('content after the root element');
        }
        var allowed = true;
        if (_r.svgDropWithContent.contains(name)) {
          problems.add('<$name> is not allowed');
          allowed = false;
        } else if (!_r.svgElements.contains(name)) {
          problems.add('<$name> is not an allowed element');
          allowed = false;
        }
        final attrs = StringBuffer();
        var selfClosing = false;
        for (;;) {
          final ws = _ws.firstMatch(text.substring(i));
          i += ws?.group(0)?.length ?? 0;
          if (i >= text.length) return invalid('unclosed tag');
          if (text.startsWith('/>', i)) {
            selfClosing = true;
            i += 2;
            break;
          }
          if (text[i] == '>') {
            i++;
            break;
          }
          final a = _name.firstMatch(text.substring(i));
          if (a == null) return invalid('bad attribute in <$name>');
          final attr = a.group(0)!.toLowerCase();
          i += a.group(0)!.length;
          final eq = _eq.firstMatch(text.substring(i));
          if (eq == null) {
            return invalid('attribute $attr needs a quoted value');
          }
          i += eq.group(0)!.length;
          final quote = i < text.length ? text[i] : '';
          if (quote != '"' && quote != "'") {
            return invalid('attribute $attr needs a quoted value');
          }
          final close = text.indexOf(quote, i + 1);
          if (close < 0) return invalid('unclosed value for $attr');
          final raw = text.substring(i + 1, close);
          i = close + 1;
          if (raw.contains('<')) return invalid('< in the value of $attr');
          final value = decodeEntities(raw);
          if (value == null) return invalid('unknown entity in $attr');
          String? problem;
          if (attr.startsWith('on')) {
            problem = 'event handler $attr is not allowed';
          } else if (!_r.svgAttributes.contains(attr)) {
            problem = 'attribute $attr is not allowed';
          } else {
            problem = attributeProblem(attr, value);
          }
          if (problem != null) {
            problems.add(problem);
          } else {
            attrs.write(' ${a.group(0)}="${_escapeAttr(value)}"');
          }
        }
        final drop = !allowed || dropDepth > 0;
        if (rebuild && !drop) {
          out.write('<${m.group(0)}$attrs${selfClosing ? '/>' : '>'}');
        }
        if (!selfClosing) {
          stack.add(name);
          dropped.add(drop);
          if (drop) dropDepth++;
        }
        continue;
      }
      final next = text.indexOf('<', i);
      final chunk = text.substring(i, next < 0 ? text.length : next);
      if (decodeEntities(chunk) == null) {
        return invalid('unknown entity in text');
      }
      if (chunk.trim().isNotEmpty && stack.isEmpty) {
        return invalid('text outside the root element');
      }
      if (rebuild && dropDepth == 0) out.write(chunk);
      i = next < 0 ? text.length : next;
    }
    if (!sawRoot) return invalid('no <svg> element');
    if (stack.isNotEmpty) return invalid('unclosed <${stack.last}>');
    return SvgReport(
      problems.isEmpty ? null : 'svg.unsafe',
      problems,
      rebuild ? out.toString() : null,
    );
  }
}
