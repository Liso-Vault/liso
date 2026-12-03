// SPDX-License-Identifier: AGPL-3.0-only
// The animated Liso vault orb: a glass sphere with orbital dial rings around an extruded
// diamond-labyrinth logo. A native port of the website's Canvas 2D `LisoVaultOrb` component.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Decorative, animated vault orb. It sizes itself to a square that fits its constraints.
///
/// Hovering with a mouse tilts the orb toward the pointer, dragging rotates it (with inertia and
/// a spring back to the idle drift), and a tap toggles the "unlocked" ring state with a pulse.
/// With reduced motion ([MediaQuery.disableAnimationsOf]) it renders a static frame.
class VaultOrb extends StatefulWidget {
  const VaultOrb({super.key, this.dark});

  /// Dark or light palette; null follows [ThemeData.brightness].
  final bool? dark;

  @override
  State<VaultOrb> createState() => _VaultOrbState();
}

class _VaultOrbState extends State<VaultOrb>
    with SingleTickerProviderStateMixin {
  final _OrbModel _model = _OrbModel();
  late final Ticker _ticker = createTicker(_onTick);
  double _lastTick = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    _model.reducedMotion = reduced;
    if (reduced) {
      if (_ticker.isActive) _ticker.stop();
      _model.changed();
    } else if (!_ticker.isActive) {
      _lastTick = 0;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    final now = elapsed.inMicroseconds / 1e6;
    final dt = math.min(0.05, now - _lastTick);
    _lastTick = now;
    _model
      ..time += dt
      ..step(dt);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _model.dispose();
    super.dispose();
  }

  void _setHover(Offset local, double side) {
    _model
      ..hoverX = local.dx / side * 2 - 1
      ..hoverY = local.dy / side * 2 - 1;
  }

  void _onTap() {
    final m = _model..unlocked = !_model.unlocked;
    if (m.reducedMotion) {
      // No animation runs to decay a pulse, so jump straight to the end state.
      m.ringExpand = m.unlocked ? 1 : 0;
    } else {
      m
        ..pulse = 1
        ..dialBoost = 1;
    }
    m.changed();
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.dark ?? Theme.of(context).brightness == Brightness.dark;
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (!constraints.hasBoundedHeight && constraints.hasBoundedWidth) {
            return AspectRatio(
              aspectRatio: 1,
              child: _orb(dark, constraints.maxWidth),
            );
          }
          final side = constraints.biggest.isFinite
              ? constraints.biggest.shortestSide
              : (constraints.hasBoundedHeight ? constraints.maxHeight : 280.0);
          return Center(
            child: SizedBox.square(dimension: side, child: _orb(dark, side)),
          );
        },
      ),
    );
  }

  Widget _orb(bool dark, double side) {
    return MouseRegion(
      cursor: SystemMouseCursors.grab,
      onEnter: (e) {
        _setHover(e.localPosition, side);
        _model
          ..isHovering = true
          ..changed();
      },
      onHover: (e) => _setHover(e.localPosition, side),
      onExit: (_) {
        _model
          ..isHovering = false
          ..isDragging = false
          ..changed();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _onTap,
        onPanDown: (_) => _model.isDragging = true,
        onPanUpdate: (d) {
          _setHover(d.localPosition, side);
          final dx = d.delta.dx;
          final dy = d.delta.dy;
          _model
            ..rotY += dx * 0.011
            ..rotX = (_model.rotX + dy * 0.011).clamp(-1.25, 1.25)
            ..velY = dx * 0.004
            ..velX = dy * 0.004
            ..changed();
        },
        onPanEnd: (_) => _model.isDragging = false,
        onPanCancel: () => _model.isDragging = false,
        child: CustomPaint(
          size: Size.square(side),
          painter: _OrbPainter(_model, dark: dark),
        ),
      ),
    );
  }
}

/// Mutable animation state, mirrored from the JS `stateRef`. Notifies the painter to repaint.
class _OrbModel extends ChangeNotifier {
  double rotX = -0.14;
  double rotY = 0.24;
  double velX = 0;
  double velY = 0;
  double hoverX = 0;
  double hoverY = 0;
  bool isHovering = false;
  bool isDragging = false;
  bool unlocked = false;
  double pulse = 0;
  double dialBoost = 0;
  double ringExpand = 0;
  double dialAngle = 0;
  double time = 0;
  bool reducedMotion = false;

  void step(double dt) {
    if (!reducedMotion) {
      final targetExpand = unlocked ? 1.0 : 0.0;
      ringExpand += (targetExpand - ringExpand) * math.min(1, dt * 4.5);
      pulse = math.max(0, pulse - dt * 1.35);
      dialBoost = math.max(0, dialBoost - dt * 1.4);
      dialAngle += dt * (0.16 + ringExpand * 0.22 + dialBoost * 3.8);

      if (!isDragging) {
        // Gentle inertia, then a soft spring toward the hover tilt or the breathing idle drift.
        final idleX = -0.14 + math.sin(time * 0.55) * 0.09;
        final idleY = 0.24 + math.cos(time * 0.42) * 0.16;
        final targetX = isHovering ? hoverY * 0.45 : idleX;
        final targetY = isHovering ? hoverX * 0.55 : idleY;

        rotX += velX;
        rotY += velY;
        final decay = math.pow(0.08, dt).toDouble();
        velX *= decay;
        velY *= decay;

        final settle = math.min(1, dt * 1.8);
        rotX += (targetX - rotX) * settle;
        rotY += (targetY - rotY) * settle;
      }
    }
    notifyListeners();
  }

  void changed() => notifyListeners();
}

// ---------------------------------------------------------------------------------------------
// Geometry (computed once).

const double _logoScale = 0.52;

/// Maps the 17x17 logo grid (u, v in [-8.5, 8.5]) onto the unit plane, rotated 45 degrees.
void _diamondPoint(List<double> out, double u, double v) {
  final un = u / 8.5 * _logoScale;
  final vn = v / 8.5 * _logoScale;
  out
    ..add((un - vn) * math.sqrt1_2)
    ..add((un + vn) * math.sqrt1_2);
}

Float64List _poly(List<(double, double)> uv) {
  final out = <double>[];
  for (final (u, v) in uv) {
    _diamondPoint(out, u, v);
  }
  return Float64List.fromList(out);
}

Float64List _roundedRect(double half, double radius, int stepsPerCorner) {
  final corners = <(double, double, double, double)>[
    (-half + radius, -half + radius, math.pi, math.pi * 1.5),
    (half - radius, -half + radius, math.pi * 1.5, math.pi * 2),
    (half - radius, half - radius, 0, math.pi * 0.5),
    (-half + radius, half - radius, math.pi * 0.5, math.pi),
  ];
  final pts = <(double, double)>[];
  for (final (cx, cy, start, end) in corners) {
    for (var i = 0; i <= stepsPerCorner; i++) {
      final a = start + (end - start) * i / stepsPerCorner;
      pts.add((cx + math.cos(a) * radius, cy + math.sin(a) * radius));
    }
  }
  return _poly(pts);
}

/// Outer rounded square of the logo frame.
final Float64List _outerRing = _roundedRect(8.5, 2.05, 6);

/// The square cut out of the frame (even-odd fill).
final Float64List _innerHole = _poly(const [
  (-6.5, -6.5),
  (-6.5, 6.5),
  (6.5, 6.5),
  (6.5, -6.5),
]);

/// The 12-vertex H-labyrinth inside the frame.
final Float64List _labyrinth = _poly(const [
  (-3.5, -6.55),
  (-1.5, -6.55),
  (-1.5, -1.35),
  (1.5, -1.35),
  (1.5, -3.5),
  (3.5, -3.5),
  (3.5, 6.55),
  (1.5, 6.55),
  (1.5, 1.35),
  (-1.5, 1.35),
  (-1.5, 3.5),
  (-3.5, 3.5),
]);

/// Golden-angle lattice nodes on the glass shell, pre-scaled by 0.96 (x, y, z triples).
final Float64List _lattice = () {
  const count = 42;
  final goldenAngle = math.pi * (3 - math.sqrt(5));
  final out = Float64List(count * 3);
  for (var i = 0; i < count; i++) {
    final y = 1 - (i / (count - 1)) * 2;
    final r = math.sqrt(math.max(0, 1 - y * y));
    final theta = goldenAngle * i;
    out[i * 3] = math.cos(theta) * r * 0.96;
    out[i * 3 + 1] = y * 0.96;
    out[i * 3 + 2] = math.sin(theta) * r * 0.96;
  }
  return out;
}();

const double _fov = 3.6;

/// Y, then X, then Z rotation (the JS `rotate3D`), with the trig hoisted out of the point loop.
/// Results land in [x], [y], [z] to avoid allocating per point.
final class _Rot {
  double _cy = 1, _sy = 0, _cx = 1, _sx = 0, _cz = 1, _sz = 0;
  double x = 0, y = 0, z = 0;

  void set(double rx, double ry, double rz) {
    _cy = math.cos(ry);
    _sy = math.sin(ry);
    _cx = math.cos(rx);
    _sx = math.sin(rx);
    _cz = math.cos(rz);
    _sz = math.sin(rz);
  }

  void apply(double px, double py, double pz) {
    final x1 = px * _cy + pz * _sy;
    final z1 = -px * _sy + pz * _cy;
    final y2 = py * _cx - z1 * _sx;
    z = py * _sx + z1 * _cx;
    x = x1 * _cz - y2 * _sz;
    y = x1 * _sz + y2 * _cz;
  }
}

Color _rgba(int r, int g, int b, double a) =>
    Color.fromRGBO(r, g, b, a.clamp(0.0, 1.0));

/// A concentric two-circle radial gradient (Canvas 2D `createRadialGradient(c, r0, c, r1)`),
/// expressed as a plain radial gradient: inside r0 is the first colour.
ui.Gradient _concentric(
  Offset c,
  double r0,
  double r1,
  List<Color> colors,
  List<double> stops,
) {
  return ui.Gradient.radial(
    c,
    r1,
    [colors.first, ...colors],
    [0, for (final s in stops) (r0 + s * (r1 - r0)) / r1],
  );
}

// ---------------------------------------------------------------------------------------------
// Painter.

class _OrbPainter extends CustomPainter {
  _OrbPainter(this.model, {required this.dark}) : super(repaint: model);

  final _OrbModel model;
  final bool dark;

  final _Rot _rot = _Rot();
  final Path _path = Path();
  final Path _path2 = Path();
  final Paint _fill = Paint()..isAntiAlias = true;
  final Paint _stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeMiterLimit = 10;
  final Paint _shadow = Paint();

  // Shader fills and strokes keep an opaque colour so the paint alpha never dims the shader.
  final Paint _grad = Paint();
  final Paint _gradStroke = Paint()..style = PaintingStyle.stroke;

  // Projection scratch output.
  double _px = 0, _py = 0, _ps = 1;

  void _project(double cx, double cy, double r) {
    _ps = _fov / (_fov - _rot.z);
    _px = cx + _rot.x * r * _ps;
    _py = cy + _rot.y * r * _ps;
  }

  void _tracePoly(
    Path path,
    Float64List pts,
    double z,
    double cx,
    double cy,
    double r,
  ) {
    for (var i = 0; i < pts.length; i += 2) {
      _rot.apply(pts[i], pts[i + 1], z);
      _project(cx, cy, r);
      if (i == 0) {
        path.moveTo(_px, _py);
      } else {
        path.lineTo(_px, _py);
      }
    }
    path.close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final m = model;
    final t = m.time;
    final cx = size.width * 0.5;
    final cy = size.height * 0.48;
    final orbR = math.min(size.width, size.height) * 0.37;
    final center = Offset(cx, cy);

    // 1. Ambient bloom.
    final bloomR = orbR * (1.42 + m.ringExpand * 0.08 + m.pulse * 0.14);
    _grad.shader = dark
        ? _concentric(
            center,
            orbR * 0.15,
            bloomR,
            [
              _rgba(0, 212, 146, 0.18 + m.ringExpand * 0.08 + m.pulse * 0.12),
              _rgba(0, 164, 101, 0.07 + m.ringExpand * 0.04),
              _rgba(0, 164, 101, 0),
            ],
            const [0, 0.5, 1],
          )
        : _concentric(
            center,
            orbR * 0.15,
            bloomR,
            [
              _rgba(0, 164, 101, 0.30 + m.ringExpand * 0.08 + m.pulse * 0.12),
              _rgba(0, 122, 74, 0.10 + m.ringExpand * 0.03),
              _rgba(0, 122, 74, 0),
            ],
            const [0, 0.52, 1],
          );
    canvas.drawCircle(center, bloomR, _grad);

    final expand = m.ringExpand * 0.09;
    final ring1TiltX = 0.42 + m.rotX * 0.85;
    final ring1TiltY = m.rotY * 0.85;
    final ring2TiltX = -0.68 + m.rotX * 0.7;
    final ring2TiltY = 0.52 + m.rotY * 0.7;
    final ring3TiltX = 1.08 + m.rotX * 0.55;
    final ring3TiltY = -0.78 + m.rotY * 0.55;

    void rings({required bool front}) {
      _ringHalf(
        canvas,
        ringRadius: 1.14 + expand,
        tiltX: ring1TiltX,
        tiltY: ring1TiltY,
        spin: m.dialAngle,
        cx: cx,
        cy: cy,
        orbR: orbR,
        front: front,
        color: front
            ? (dark ? _rgba(2, 242, 151, 0.48) : _rgba(0, 122, 74, 0.62))
            : (dark ? _rgba(2, 242, 151, 0.16) : _rgba(0, 122, 74, 0.22)),
        lineWidth: front ? 1.3 : 1.1,
        withTicks: true,
        packetCount: 0,
      );
      _ringHalf(
        canvas,
        ringRadius: 0.92 + expand * 0.8,
        tiltX: ring2TiltX,
        tiltY: ring2TiltY,
        spin: -m.dialAngle * 1.15,
        cx: cx,
        cy: cy,
        orbR: orbR,
        front: front,
        color: front
            ? (dark ? _rgba(0, 255, 213, 0.36) : _rgba(0, 140, 112, 0.52))
            : (dark ? _rgba(0, 255, 213, 0.14) : _rgba(0, 140, 112, 0.2)),
        lineWidth: front ? 1.15 : 1,
        withTicks: false,
        packetCount: 2,
      );
      _ringHalf(
        canvas,
        ringRadius: 1.27 + expand * 1.1,
        tiltX: ring3TiltX,
        tiltY: ring3TiltY,
        spin: m.dialAngle * 0.65,
        cx: cx,
        cy: cy,
        orbR: orbR,
        front: front,
        color: front
            ? (dark ? _rgba(255, 255, 255, 0.2) : _rgba(10, 40, 30, 0.3))
            : (dark ? _rgba(255, 255, 255, 0.08) : _rgba(10, 40, 30, 0.12)),
        lineWidth: front ? 1 : 0.9,
        withTicks: false,
        packetCount: 1,
      );
    }

    // 2. Back halves of the orbital rings.
    rings(front: false);

    // 3. Glass sphere body.
    _grad.shader = ui.Gradient.radial(
      center,
      orbR,
      dark
          ? [
              _rgba(38, 56, 48, 0.68),
              _rgba(18, 22, 20, 0.88),
              _rgba(10, 16, 14, 0.94),
              _rgba(2, 242, 151, 0.26),
            ]
          : [
              _rgba(36, 132, 97, 0.96),
              _rgba(12, 80, 57, 0.97),
              _rgba(6, 52, 38, 0.98),
              _rgba(2, 242, 151, 0.42),
            ],
      const [0, 0.55, 0.86, 1],
      TileMode.clamp,
      null,
      Offset(cx - orbR * 0.32, cy - orbR * 0.34),
      orbR * 0.08,
    );
    canvas.drawCircle(center, orbR, _grad);

    // Back lattice nodes inside the glass.
    _rot.set(m.rotX * 0.8, m.rotY * 0.8 + t * 0.08, 0);
    _fill.color = _rgba(2, 242, 151, dark ? 0.14 : 0.2);
    for (var i = 0; i < _lattice.length; i += 3) {
      _rot.apply(_lattice[i], _lattice[i + 1], _lattice[i + 2]);
      if (_rot.z >= 0) continue;
      _project(cx, cy, orbR);
      canvas.drawCircle(Offset(_px, _py), 1.15, _fill);
    }

    // 4. The extruded diamond-labyrinth logo.
    final floatY = m.reducedMotion ? 0.0 : math.sin(t * 1.4) * 4;
    final coreScale =
        orbR * (1 + m.ringExpand * 0.045 + math.sin(m.pulse * math.pi) * 0.05);
    _coreMark(
      canvas,
      rx: m.rotX,
      ry: m.rotY,
      rz: math.sin(t * 0.4) * 0.04,
      cx: cx,
      cy: cy + floatY,
      r: coreScale,
      time: t,
      unlockedAmt: m.ringExpand,
      pulse: m.pulse,
    );

    // 5. Front lattice nodes.
    _rot.set(m.rotX * 0.8, m.rotY * 0.8 + t * 0.08, 0);
    for (var i = 0; i < _lattice.length; i += 3) {
      _rot.apply(_lattice[i], _lattice[i + 1], _lattice[i + 2]);
      if (_rot.z < 0) continue;
      _project(cx, cy, orbR);
      final alpha = 0.1 + _rot.z * 0.28;
      _fill.color = _rgba(2, 242, 151, alpha);
      canvas.drawCircle(Offset(_px, _py), 1.3 * _ps, _fill);
    }

    // Fresnel rim.
    _gradStroke
      ..strokeWidth = 1.4
      ..shader = ui.Gradient.linear(
        Offset(cx - orbR, cy - orbR),
        Offset(cx + orbR, cy + orbR),
        dark
            ? [
                _rgba(255, 255, 255, 0.34),
                _rgba(2, 242, 151, 0.24),
                _rgba(0, 255, 213, 0.42),
              ]
            : [
                _rgba(255, 255, 255, 0.55),
                _rgba(2, 242, 151, 0.3),
                _rgba(0, 255, 213, 0.55),
              ],
        const [0, 0.45, 1],
      );
    canvas.drawCircle(center, orbR, _gradStroke);

    // Upper-left gloss and the lower-right emerald bounce, clipped to the glass.
    canvas
      ..save()
      ..clipPath(
        _path
          ..reset()
          ..addOval(Rect.fromCircle(center: center, radius: orbR - 2)),
      );
    final box = Rect.fromCircle(center: center, radius: orbR);
    _grad.shader = ui.Gradient.radial(
      Offset(cx - orbR * 0.32, cy - orbR * 0.36),
      orbR * 0.65,
      [
        _rgba(255, 255, 255, dark ? 0.22 : 0.3),
        _rgba(255, 255, 255, dark ? 0.04 : 0.06),
        _rgba(255, 255, 255, 0),
      ],
      const [0, 0.45, 1],
      TileMode.clamp,
      null,
      Offset(cx - orbR * 0.42, cy - orbR * 0.48),
      orbR * 0.02,
    );
    canvas.drawRect(box, _grad);
    _grad.shader = ui.Gradient.radial(
      Offset(cx + orbR * 0.32, cy + orbR * 0.38),
      orbR * 0.7,
      [_rgba(0, 255, 213, dark ? 0.22 : 0.26), _rgba(0, 255, 213, 0)],
      const [0, 1],
      TileMode.clamp,
      null,
      Offset(cx + orbR * 0.42, cy + orbR * 0.48),
      orbR * 0.04,
    );
    canvas
      ..drawRect(box, _grad)
      ..restore();

    // 6. Tap shockwave.
    if (m.pulse > 0.01) {
      _stroke
        ..strokeWidth = 2.2 * m.pulse
        ..color = dark
            ? _rgba(0, 255, 213, m.pulse * 0.65)
            : _rgba(0, 122, 74, m.pulse * 0.6);
      canvas.drawCircle(center, orbR * (0.65 + (1 - m.pulse) * 0.85), _stroke);
    }

    // 7. Front halves of the orbital rings.
    rings(front: true);
  }

  void _ringHalf(
    Canvas canvas, {
    required double ringRadius,
    required double tiltX,
    required double tiltY,
    required double spin,
    required double cx,
    required double cy,
    required double orbR,
    required bool front,
    required Color color,
    required double lineWidth,
    required bool withTicks,
    required int packetCount,
  }) {
    const segs = 96;
    _rot.set(tiltX, tiltY, 0);

    // Arc segments on this side of the z = 0 plane.
    _path.reset();
    var drawing = false;
    for (var i = 0; i <= segs; i++) {
      final a = i / segs * math.pi * 2 + spin;
      _rot.apply(math.cos(a) * ringRadius, 0, math.sin(a) * ringRadius);
      if ((_rot.z >= 0) == front) {
        _project(cx, cy, orbR);
        if (!drawing) {
          _path.moveTo(_px, _py);
          drawing = true;
        } else {
          _path.lineTo(_px, _py);
        }
      } else {
        drawing = false;
      }
    }
    _stroke
      ..strokeWidth = lineWidth
      ..color = color;
    canvas.drawPath(_path, _stroke);

    // Vault-dial tick marks.
    if (withTicks) {
      const ticks = 72;
      for (var i = 0; i < ticks; i++) {
        final a = i / ticks * math.pi * 2 + spin;
        final major = i % 9 == 0;
        final rIn = ringRadius - (major ? 0.055 : 0.028);
        final rOut = ringRadius + (major ? 0.025 : 0.012);
        final ca = math.cos(a);
        final sa = math.sin(a);
        _rot.apply(ca * rIn, 0, sa * rIn);
        final zIn = _rot.z;
        if ((zIn >= 0) != front) continue;
        _project(cx, cy, orbR);
        final ax = _px, ay = _py;
        _rot.apply(ca * rOut, 0, sa * rOut);
        _project(cx, cy, orbR);
        final depthAlpha = front ? 0.42 + zIn * 0.4 : 0.14;
        _stroke
          ..strokeWidth = major ? 1.5 : 0.9
          ..color = dark
              ? (major
                    ? _rgba(2, 242, 151, depthAlpha)
                    : _rgba(210, 245, 230, depthAlpha * 0.55))
              : (major
                    ? _rgba(0, 122, 74, depthAlpha)
                    : _rgba(10, 40, 30, depthAlpha * 0.5));
        canvas.drawLine(Offset(ax, ay), Offset(_px, _py), _stroke);
      }
    }

    // Orbiting sync packets with fading trails.
    for (var k = 0; k < packetCount; k++) {
      final unlockedAmt = model.ringExpand;
      final baseAngle =
          spin * (1.8 + unlockedAmt * 0.9) + k * math.pi * 2 / packetCount;
      const trailSteps = 12;
      for (var s = trailSteps; s >= 0; s--) {
        final a = baseAngle - s * 0.045;
        _rot.apply(math.cos(a) * ringRadius, 0, math.sin(a) * ringRadius);
        if ((_rot.z >= 0) != front) continue;
        _project(cx, cy, orbR);
        final frac = 1 - s / trailSteps;
        final dotR = (s == 0 ? 3.2 : 1.7 * frac) * _ps;
        if (dotR <= 0) continue;
        final alpha = frac * (front ? 0.92 : 0.32);
        _fill.color = dark
            ? (s == 0
                  ? _rgba(0, 255, 213, alpha)
                  : _rgba(2, 242, 151, alpha * 0.65))
            : (s == 0
                  ? _rgba(0, 122, 74, alpha)
                  : _rgba(0, 150, 92, alpha * 0.6));
        canvas.drawCircle(Offset(_px, _py), dotR, _fill);
      }
    }
  }

  void _coreMark(
    Canvas canvas, {
    required double rx,
    required double ry,
    required double rz,
    required double cx,
    required double cy,
    required double r,
    required double time,
    required double unlockedAmt,
    required double pulse,
  }) {
    const depth = 0.075;
    const slices = 9;
    _rot.set(rx, ry, rz);

    // Layer the extrusion back to front whichever way the logo faces.
    _rot.apply(0, 0, 1);
    final flip = _rot.z < 0;

    for (var i = 0; i <= slices; i++) {
      final st = i / slices;
      final z = flip ? depth - st * depth * 2 : -depth + st * depth * 2;
      final frontFace = i == slices;

      _path
        ..reset()
        ..fillType = PathFillType.evenOdd;
      _tracePoly(_path, _outerRing, z, cx, cy, r);
      _tracePoly(_path, _innerHole, z, cx, cy, r);
      _path2
        ..reset()
        ..fillType = PathFillType.nonZero;
      _tracePoly(_path2, _labyrinth, z, cx, cy, r);

      if (frontFace) {
        final face = ui.Gradient.linear(
          Offset(cx - r * 0.45, cy - r * 0.55),
          Offset(cx + r * 0.45, cy + r * 0.55),
          const [Color(0xFF02F297), Color(0xFF00D68F), Color(0xFF00FFD5)],
          const [0, 0.55, 1],
        );
        final sheenOffset = math.sin(time * 0.9 + ry * 2.2) * r * 0.45;
        final sheenFrom = Offset(cx + sheenOffset - r * 0.3, cy - r * 0.45);
        final sheenTo = Offset(cx + sheenOffset + r * 0.3, cy + r * 0.45);
        ui.Gradient sheen(double a) => ui.Gradient.linear(
          sheenFrom,
          sheenTo,
          [
            _rgba(255, 255, 255, 0),
            _rgba(255, 255, 255, a),
            _rgba(255, 255, 255, 0),
          ],
          const [0, 0.5, 1],
        );

        // Frame: glow (Canvas 2D shadowBlur, sigma = blur / 2), gradient, sheen.
        final blur = 22 + pulse * 14;
        _shadow
          ..color = _rgba(2, 242, 151, 0.42 + unlockedAmt * 0.25 + pulse * 0.3)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur / 2);
        canvas.drawPath(_path, _shadow);
        _grad.shader = face;
        canvas.drawPath(_path, _grad);
        _grad.shader = sheen(0.24);
        canvas.drawPath(_path, _grad);

        // Labyrinth: gradient, sheen, rim.
        _grad.shader = face;
        canvas.drawPath(_path2, _grad);
        _grad.shader = sheen(0.28);
        canvas.drawPath(_path2, _grad);
        _stroke
          ..strokeWidth = 0.9
          ..color = _rgba(220, 255, 244, 0.35);
        canvas.drawPath(_path2, _stroke);

        // Outer frame rim.
        _path2.reset();
        _tracePoly(_path2, _outerRing, z, cx, cy, r);
        _stroke
          ..strokeWidth = 1.1
          ..color = _rgba(220, 255, 244, 0.45);
        canvas.drawPath(_path2, _stroke);
      } else {
        // Extrusion walls, darker and more transparent toward the back.
        final shade = 0.16 + st * 0.42;
        _fill.color = _rgba(
          0,
          (90 + st * 115).round(),
          (72 + st * 88).round(),
          shade,
        );
        canvas
          ..drawPath(_path, _fill)
          ..drawPath(_path2, _fill);
      }
    }
  }

  @override
  bool shouldRepaint(_OrbPainter oldDelegate) =>
      oldDelegate.dark != dark || oldDelegate.model != model;
}
