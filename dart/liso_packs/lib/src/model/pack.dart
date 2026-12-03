// SPDX-License-Identifier: Apache-2.0
import '../validator.dart';
import 'template.dart';

class ThemeTokens {
  ThemeTokens.fromJson(Map<String, Object?> j)
    : id = j['id']! as String,
      title = j['title']! as String,
      dark = j['brightness'] == 'dark',
      isDefault = j['default'] == true,
      pair = j['pair'] as String?,
      radius = (j['radius'] as num?)?.toInt(),
      colors = (j['tokens']! as Map<String, Object?>).cast<String, String>();

  final String id;
  final String title;
  final bool dark;
  final bool isDefault;
  final String? pair;
  final int? radius;

  /// Token name (`background`, `primary`...) to `#RRGGBB` or `#RRGGBBAA`.
  final Map<String, String> colors;

  /// ARGB int for a token (for Flutter's `Color`), or null.
  int? argb(String token) {
    final hex = colors[token];
    if (hex == null) return null;
    final rgb = int.parse(hex.substring(1, 7), radix: 16);
    final a = hex.length == 9
        ? int.parse(hex.substring(7, 9), radix: 16)
        : 0xFF;
    return (a << 24) | rgb;
  }
}

class CliBinding {
  const CliBinding(
    this.name,
    this.field, {
    required this.optional,
    required this.isFlag,
  });
  final String name;
  final String field;
  final bool optional;
  final bool isFlag;
}

/// A `liso run` recipe: which template fields go into which environment variables or flags.
class CliPlugin {
  CliPlugin.fromJson(Map<String, Object?> j)
    : id = j['id']! as String,
      title = j['title']! as String,
      command = j['command']! as String,
      templateId = j['template']! as String,
      bindings = [
        for (final e
            in (j['env'] as List<Object?>? ?? const [])
                .cast<Map<String, Object?>>())
          CliBinding(
            e['name']! as String,
            e['field']! as String,
            optional: e['optional'] == true,
            isFlag: false,
          ),
        for (final e
            in (j['flags'] as List<Object?>? ?? const [])
                .cast<Map<String, Object?>>())
          CliBinding(
            e['flag']! as String,
            e['field']! as String,
            optional: e['optional'] == true,
            isFlag: true,
          ),
      ];

  final String id;
  final String title;
  final String command;
  final String templateId;
  final List<CliBinding> bindings;

  /// Environment and extra argv for an item's field values. Throws [StateError] when a required
  /// field is empty. Values are passed as separate argv entries, never through a shell.
  ({Map<String, String> env, List<String> args}) resolve(
    Map<String, String> fields,
  ) {
    final env = <String, String>{};
    final args = <String>[];
    for (final b in bindings) {
      final v = fields[b.field];
      if (v == null || v.isEmpty) {
        if (b.optional) continue;
        throw StateError('field ${b.field} is empty');
      }
      if (b.isFlag) {
        args.addAll([b.name, v]);
      } else {
        env[b.name] = v;
      }
    }
    return (env: env, args: args);
  }
}

/// A validated pack, parsed into the parts the app uses.
class LoadedPack {
  LoadedPack({
    required this.id,
    required this.title,
    required this.summary,
    required this.icon,
    required this.version,
    required this.trust,
    required this.result,
    required this.templates,
    required this.blueprints,
    required this.domains,
    required this.policies,
    required this.wordlists,
    required this.importers,
    required this.audits,
    required this.themes,
    required this.cliPlugins,
    required this.icons,
  });

  final String id;
  final String title;
  final String summary;
  final String icon;
  final String version;
  final PackTrust trust;
  final PackCheckResult result;
  final List<Template> templates;
  final List<Map<String, Object?>> blueprints;
  final List<Map<String, Object?>> domains;
  final List<Map<String, Object?>> policies;

  /// Wordlist name to its words.
  final Map<String, List<String>> wordlists;
  final List<Map<String, Object?>> importers;
  final List<Map<String, Object?>> audits;
  final List<ThemeTokens> themes;
  final List<CliPlugin> cliPlugins;

  /// `looks/icons/<name>.svg` to sanitized SVG text.
  final Map<String, String> icons;
}
