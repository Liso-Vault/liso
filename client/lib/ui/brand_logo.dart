// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:path_parsing/path_parsing.dart';

/// A single-path 24x24 brand mark from `assets/brands/<slug>.svg` (Simple Icons, CC0-1.0),
/// drawn with a [CustomPainter], so no SVG renderer is needed.
///
/// The logos are trademarks of their owners and are only used to identify import sources.
class BrandLogo extends StatefulWidget {
  const BrandLogo({
    super.key,
    required this.slug,
    required this.color,
    this.size = 24,
  });

  final String slug;
  final Color color;
  final double size;

  /// Parsed paths by slug; the assets never change while the app runs.
  static final Map<String, Future<Path?>> _cache = {};

  static Future<Path?> load(String slug) => _cache[slug] ??= _load(slug);

  static Future<Path?> _load(String slug) async {
    try {
      final svg = await rootBundle.loadString('assets/brands/$slug.svg');
      final d = RegExp(r'<path[^>]*\sd="([^"]+)"').firstMatch(svg)?.group(1);
      return d == null ? null : parsePath(d);
    } on Object {
      return null;
    }
  }

  /// SVG path data → [Path] (full syntax, including arcs, via `path_parsing`).
  static Path parsePath(String d) {
    final proxy = _PathProxy();
    writeSvgPathDataToPath(d, proxy);
    return proxy.path;
  }

  @override
  State<BrandLogo> createState() => _BrandLogoState();
}

class _BrandLogoState extends State<BrandLogo> {
  Path? _path;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(BrandLogo old) {
    super.didUpdateWidget(old);
    if (old.slug != widget.slug) _resolve();
  }

  void _resolve() {
    final slug = widget.slug;
    BrandLogo.load(slug).then((p) {
      if (mounted && slug == widget.slug) setState(() => _path = p);
    });
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: widget.size,
    child: _path == null
        ? null
        : CustomPaint(painter: _BrandPainter(_path!, widget.color)),
  );
}

/// Synchronous vector paint for an already-parsed 24x24 [Path] (used by [BrandCatalog]).
class BrandMark extends StatelessWidget {
  const BrandMark({
    super.key,
    required this.path,
    required this.color,
    this.size = 24,
  });

  final Path path;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(painter: _BrandPainter(path, color)),
  );
}

class _BrandPainter extends CustomPainter {
  _BrandPainter(this.path, this.color);

  final Path path;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 24, size.height / 24)
      ..drawPath(
        path,
        Paint()
          ..color = color
          ..isAntiAlias = true,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_BrandPainter old) =>
      old.path != path || old.color != color;
}

class _PathProxy extends PathProxy {
  final Path path = Path();

  @override
  void moveTo(double x, double y) => path.moveTo(x, y);

  @override
  void lineTo(double x, double y) => path.lineTo(x, y);

  @override
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) => path.cubicTo(x1, y1, x2, y2, x3, y3);

  @override
  void close() => path.close();
}

/// [brand] when it reads on [backdrop] (WCAG contrast of at least 3:1), otherwise [fallback].
/// Keeps near-black marks (Apple, Dashlane) visible in dark mode.
Color legibleBrandColor(Color brand, Color backdrop, Color fallback) {
  final a = brand.computeLuminance(), b = backdrop.computeLuminance();
  final ratio = (a > b ? a + 0.05 : b + 0.05) / (a > b ? b + 0.05 : a + 0.05);
  return ratio >= 3 ? brand : fallback;
}
