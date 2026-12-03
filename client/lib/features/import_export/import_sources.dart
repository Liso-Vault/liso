// SPDX-License-Identifier: AGPL-3.0-only
import 'package:material_ui/material_ui.dart';

/// Where an importer's export comes from; the import screen shows one group at a time.
enum ImportGroup { managers, browsers, files }

/// Display data for a pack importer: its group, brand logo (if bundled) and labels.
class ImportSource {
  const ImportSource({
    required this.id,
    required this.name,
    required this.format,
    required this.group,
    this.logo,
    this.color,
  });

  /// Importer id, e.g. `liso.import.bitwarden-csv`.
  final String id;

  /// Product name without the format, e.g. `Bitwarden`.
  final String name;

  /// File format from the title, e.g. `CSV`; empty when the title names none.
  final String format;
  final ImportGroup group;

  /// `assets/brands/<logo>.svg` (Simple Icons slug), or null to show a monogram.
  final String? logo;

  /// Brand colour from Simple Icons.
  final Color? color;

  /// Maps an importer `(id, title)` from `liso.importers.available`. Unknown importers (for
  /// example from community packs) land in [ImportGroup.managers] without a logo.
  factory ImportSource.from(String id, String title) {
    final m = RegExp(r'^(.*?)\s*\(([^()]+)\)\s*$').firstMatch(title);
    final name = (m?.group(1) ?? title).trim();
    final format = (m?.group(2) ?? '').trim();
    // `liso.import.bitwarden-csv` → `bitwarden`.
    final key = id.split('.').last.split('-').first.toLowerCase();
    final brand = _brands[key];
    return ImportSource(
      id: id,
      name: name.isEmpty ? title : name,
      format: format,
      group: _groups[key] ?? ImportGroup.managers,
      logo: brand?.$1,
      color: brand == null ? null : Color(0xFF000000 | brand.$2),
    );
  }

  /// Importer key → (Simple Icons slug, brand hex). Simple Icons 16.36.0, CC0-1.0. NordPass
  /// and Proton Pass are not in Simple Icons and use the monogram.
  static const Map<String, (String, int)> _brands = {
    'bitwarden': ('bitwarden', 0x175DDC),
    'onepassword': ('1password', 0x145FE4),
    'apple': ('apple', 0x000000),
    'chrome': ('googlechrome', 0x4285F4),
    'firefox': ('firefoxbrowser', 0xFF7139),
    'lastpass': ('lastpass', 0xD32D27),
    'keepass': ('keepassxc', 0x6CAC4D),
    'keepassxc': ('keepassxc', 0x6CAC4D),
    'dashlane': ('dashlane', 0x0E353D),
  };

  static const Map<String, ImportGroup> _groups = {
    'chrome': ImportGroup.browsers,
    'edge': ImportGroup.browsers,
    'brave': ImportGroup.browsers,
    'firefox': ImportGroup.browsers,
    'safari': ImportGroup.browsers,
    'opera': ImportGroup.browsers,
    'vivaldi': ImportGroup.browsers,
    'generic': ImportGroup.files,
    'csv': ImportGroup.files,
    'json': ImportGroup.files,
  };
}
