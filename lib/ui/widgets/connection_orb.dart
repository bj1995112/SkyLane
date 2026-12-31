import 'dart:math' as math;
import 'dart:ui' as ui show PathMetric;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';

/// Built-in home connection-orb styles. The persisted values live
/// in `AppSettings.connectionOrbStyle`; unknown values normalize
/// to the recommended rainbow particle orb.
abstract final class ConnectionOrbStyles {
  static const String rainbowParticles = 'rainbowParticles';
  static const String glassCloud = 'glassCloud';
  static const String deepSpace = 'deepSpace';
  static const String earthRoute = 'earthRoute';
  static const String minimalBreathing = 'minimalBreathing';

  static const List<String> values = <String>[
    rainbowParticles,
    glassCloud,
    deepSpace,
    earthRoute,
    minimalBreathing,
  ];

  static String normalize(String? value) =>
      values.contains(value) ? value! : rainbowParticles;
}

/// Standard duration of one clockwise orb turn at 100% speed.
/// The custom speed setting scales this duration; the painter
/// itself always rotates clockwise.
Duration connectionOrbDuration(int speedPercent) {
  final int speed = speedPercent.clamp(50, 200).toInt();
  return Duration(milliseconds: (6000 * 100 / speed).round());
}

/// The large home connection orb.
///
/// The centre intentionally carries only the state label
/// （已连接 / 未连接 / 连接中…): no power icon, cloud, latency or
/// other decoration competes with it. Every rotating element in
/// every style turns clockwise; [animation] is the phase source
/// and repaint listenable, so a frame repaints only this orb.
class ConnectionOrb extends StatelessWidget {
  const ConnectionOrb({
    super.key,
    required this.style,
    required this.seedColor,
    required this.particlesEnabled,
    required this.active,
    required this.busy,
    required this.label,
    required this.animation,
    this.size = 216,
  });

  final String style;
  final Color seedColor;
  final bool particlesEnabled;
  final bool active;
  final bool busy;

  /// Centre state text only, already localized by the caller.
  final String label;
  final Animation<double> animation;
  final double size;

  @override
  Widget build(BuildContext context) {
    final String normalized = ConnectionOrbStyles.normalize(style);
    final SkyPalette palette = context.palette;
    final bool darkCentre =
        normalized == ConnectionOrbStyles.deepSpace && (active || busy);
    final Color centreColor = darkCentre
        ? const Color(0xE61B1838)
        : Color.alphaBlend(
            palette.surface.withValues(alpha: 0.94),
            palette.backgroundRaised,
          );
    final Color labelColor = !active && !busy
        ? palette.textMuted
        : darkCentre
            ? Colors.white
            : palette.textPrimary;
    return SizedBox(
      key: ValueKey<String>('connection-orb-$normalized'),
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          // Isolated raster: the rotating painter repaints only
          // its own layer each frame, never the centre disc /
          // label / shadow below, and scrolling composites the
          // cached disc instead of re-rasterising its shadow.
          RepaintBoundary(
            child: CustomPaint(
              size: Size.square(size),
              painter: _ConnectionOrbPainter(
                palette: palette,
                style: normalized,
                seedColor: seedColor,
                particlesEnabled: particlesEnabled,
                active: active,
                busy: busy,
                animation: animation,
              ),
            ),
          ),
          RepaintBoundary(
            child: Container(
              width: size * 0.58,
              height: size * 0.58,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: centreColor,
                border: Border.all(
                  color: palette.borderStrong.withValues(alpha: 0.55),
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: palette.shadowColor,
                    // Blur downgraded 24 → 14 (same colour /
                    // offset / spread): the soft edge reads the
                    // same at orb size, the raster is cheaper.
                    blurRadius: 14,
                    offset: const Offset(0, 10),
                    spreadRadius: -12,
                  ),
                ],
              ),
              alignment: Alignment.center,
              padding: EdgeInsets.symmetric(horizontal: size * 0.055),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  style: AppText.of(context).numeric(
                    size: math.max(15, size * 0.098),
                    color: labelColor,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Self-animating orb used by the settings preview. It follows
/// the same clockwise phase, custom colour, speed and particle
/// switch as the home orb; system reduced motion freezes it at
/// an attractive settled phase instead of spinning.
class ConnectionOrbPreview extends StatefulWidget {
  const ConnectionOrbPreview({
    super.key,
    required this.style,
    required this.seedColor,
    required this.speedPercent,
    required this.particlesEnabled,
    required this.label,
    this.size = 176,
    this.active = true,
  });

  final String style;
  final Color seedColor;
  final int speedPercent;
  final bool particlesEnabled;
  final String label;
  final double size;

  /// False while its page is not in front: the preview ticker
  /// stops instead of spinning off-screen. (The shell also
  /// mutes off-tab tickers via TickerMode; this covers hosts
  /// that keep the preview mounted some other way.)
  final bool active;

  @override
  State<ConnectionOrbPreview> createState() => _ConnectionOrbPreviewState();
}

class _ConnectionOrbPreviewState extends State<ConnectionOrbPreview>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: connectionOrbDuration(widget.speedPercent),
      value: 0.16,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(ConnectionOrbPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.speedPercent != widget.speedPercent) {
      final double phase = _controller.value;
      final bool wasAnimating = _controller.isAnimating;
      _controller
        ..stop()
        ..duration = connectionOrbDuration(widget.speedPercent)
        ..value = phase;
      if (wasAnimating && !_reduceMotion && widget.active) {
        _controller.repeat();
      }
    }
    _syncAnimation();
  }

  void _syncAnimation() {
    if (_reduceMotion) {
      if (_controller.isAnimating) _controller.stop();
      _controller.value = 0.16;
    } else if (!widget.active) {
      // Off-front page: freeze where it is, resume on return.
      if (_controller.isAnimating) _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ConnectionOrb(
      style: widget.style,
      seedColor: widget.seedColor,
      particlesEnabled: widget.particlesEnabled,
      active: true,
      busy: false,
      label: widget.label,
      animation: _controller,
      size: widget.size,
    );
  }
}

/// Three-line node information directly below the connection
/// orb, in the approved default layout:
///
///   node name  66ms
///   Proxy池 · 自动 · VLESS · 中国香港
///   20:56 已测速 · 下次测速 21:11
///
/// The five visibility switches are independent. Hiding one
/// part collapses only that part (and its line when nothing is
/// left on it); the orb graphic, colour and clockwise motion
/// above it never change. Home feeds real exit data, the
/// settings preview feeds the same layout with sample wording.
/// Each line may wrap to a second centred line rather than
/// ellipsizing a long node name (or the joined pool/protocol
/// and probe wordings at large text sizes); short wording
/// stays on one line, so the usual height is unchanged. Only
/// the latency figure itself stays single-line.
class ConnectionOrbNodeInfo extends StatelessWidget {
  const ConnectionOrbNodeInfo({
    super.key,
    required this.showNodeName,
    required this.showPoolMode,
    required this.showLatency,
    required this.showProtocolRegion,
    required this.showProbeTime,
    required this.nodeName,
    required this.latencyLabel,
    required this.latencyColor,
    required this.poolModeLabel,
    required this.protocolRegionLabel,
    required this.probeTimeLabel,
  });

  final bool showNodeName;
  final bool showPoolMode;
  final bool showLatency;
  final bool showProtocolRegion;
  final bool showProbeTime;
  final String nodeName;
  final String latencyLabel;
  final Color latencyColor;
  final String poolModeLabel;
  final String protocolRegionLabel;
  final String probeTimeLabel;

  bool get _showFirstLine =>
      (showNodeName && nodeName.isNotEmpty) ||
      (showLatency && latencyLabel.isNotEmpty);

  String get _secondLine => <String>[
        if (showPoolMode && poolModeLabel.isNotEmpty) poolModeLabel,
        if (showProtocolRegion && protocolRegionLabel.isNotEmpty)
          protocolRegionLabel,
      ].join(' · ');

  bool get _showThirdLine => showProbeTime && probeTimeLabel.isNotEmpty;

  /// True when every switch is off (or no part has data), so the
  /// caller can fall back to its plain state hint.
  bool get isEmpty => !_showFirstLine && _secondLine.isEmpty && !_showThirdLine;

  @override
  Widget build(BuildContext context) {
    if (isEmpty) return const SizedBox.shrink();
    final AppText text = AppText.of(context);
    return Column(
      key: const ValueKey<String>('connection-orb-node-info'),
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (_showFirstLine)
          Row(
            key: const ValueKey<String>('connection-orb-node-info-line-1'),
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (showNodeName && nodeName.isNotEmpty)
                Flexible(
                  child: Text(
                    nodeName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: text
                        .body(context.palette.textPrimary)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              if (showNodeName &&
                  nodeName.isNotEmpty &&
                  showLatency &&
                  latencyLabel.isNotEmpty)
                const SizedBox(width: AppSpacing.sm),
              if (showLatency && latencyLabel.isNotEmpty)
                Text(
                  latencyLabel,
                  maxLines: 1,
                  style: text
                      .body(latencyColor)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
            ],
          ),
        if (_secondLine.isNotEmpty)
          Text(
            _secondLine,
            key: const ValueKey<String>('connection-orb-node-info-line-2'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: text.bodySmall(),
          ),
        if (_showThirdLine)
          Text(
            probeTimeLabel,
            key: const ValueKey<String>('connection-orb-node-info-line-3'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: text.caption(),
          ),
      ],
    );
  }
}

class _ConnectionOrbPainter extends CustomPainter {
  _ConnectionOrbPainter({
    required this.palette,
    required this.style,
    required this.seedColor,
    required this.particlesEnabled,
    required this.active,
    required this.busy,
    required this.animation,
  }) : super(repaint: animation);

  final SkyPalette palette;
  final String style;
  final Color seedColor;
  final bool particlesEnabled;
  final bool active;
  final bool busy;
  final Animation<double> animation;

  bool get _lit => active || busy;

  /// Seed hue, converted once per painter instead of once per
  /// _hue call (a frame calls _hue a dozen-plus times).
  late final double _seedHue = HSLColor.fromColor(seedColor).hue;

  /// Dashed-path metric cache: the particle-river / route-arc
  /// path depends only on centre + radius, so across animation
  /// frames (same painter, repaint listenable) its metrics are
  /// computed once, not per frame. Rebuilt when the geometry
  /// key changes.
  (Offset, double, bool)? _dashKey;
  Path? _dashPath;
  List<ui.PathMetric>? _dashMetrics;

  Path _cachedDashPath(
    Offset center,
    double radius,
    bool arc,
    Path Function() build,
  ) {
    final (Offset, double, bool) key = (center, radius, arc);
    if (_dashKey != key || _dashPath == null) {
      _dashKey = key;
      _dashPath = build();
      _dashMetrics = null;
    }
    return _dashPath!;
  }

  Color _hue(double offset, double saturation, double lightness,
      {double alpha = 1}) {
    final double hue = (_seedHue + offset) % 360;
    final Color color = HSLColor.fromAHSL(
      1,
      hue < 0 ? hue + 360 : hue,
      _lit ? saturation : saturation * 0.18,
      _lit ? lightness : 0.72,
    ).toColor();
    return color.withValues(alpha: alpha);
  }

  Color get _seed => _hue(0, 0.72, 0.56);
  Color get _accent => _hue(-58, 0.78, 0.52);
  Color get _warm => _hue(72, 0.82, 0.62);

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double phase = animation.value;
    final double breathe = _lit ? 0.5 + 0.5 * math.sin(phase * 2 * math.pi) : 0;
    final double radius = size.width / 2 * (0.982 + 0.018 * breathe);

    switch (style) {
      case ConnectionOrbStyles.glassCloud:
        _paintGlassCloud(canvas, center, radius, phase, breathe);
      case ConnectionOrbStyles.deepSpace:
        _paintDeepSpace(canvas, center, radius, phase, breathe);
      case ConnectionOrbStyles.earthRoute:
        _paintEarthRoute(canvas, center, radius, phase, breathe);
      case ConnectionOrbStyles.minimalBreathing:
        _paintMinimal(canvas, center, radius, phase, breathe);
      default:
        _paintRainbow(canvas, center, radius, phase, breathe);
    }
  }

  void _paintRainbow(
    Canvas canvas,
    Offset center,
    double radius,
    double phase,
    double breathe,
  ) {
    // Clockwise rainbow annulus: the sweep gradient itself is
    // rotated clockwise, so each colour travels around the ring
    // and changes position instead of staying fixed.
    final Rect bounds = Rect.fromCircle(center: center, radius: radius);
    final Paint ring = Paint()
      ..shader = SweepGradient(
        colors: <Color>[
          _hue(-112, 0.72, 0.52),
          _hue(-56, 0.80, 0.52),
          _seed,
          _hue(64, 0.82, 0.64),
          _hue(128, 0.88, 0.58),
          _hue(192, 0.72, 0.52),
          _hue(-112, 0.72, 0.52),
        ],
        transform: GradientRotation(phase * 2 * math.pi),
      ).createShader(bounds);
    canvas.drawCircle(center, radius, ring);

    // Glassy inner field under the particle ring and river.
    final double inner = radius * 0.865;
    canvas.drawCircle(
      center,
      inner,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.45, -0.55),
          colors: <Color>[
            Colors.white.withValues(alpha: _lit ? 0.98 : 0.82),
            _hue(-48, 0.72, 0.88),
            _hue(0, 0.62, 0.76),
          ],
          stops: const <double>[0, 0.52, 1],
        ).createShader(Rect.fromCircle(center: center, radius: inner)),
    );

    if (particlesEnabled && _lit) {
      _particleRing(
        canvas,
        center,
        radius * 0.76,
        phase,
        Colors.white.withValues(alpha: 0.92),
        count: 28,
        dotRadius: radius * 0.021,
      );
      _particleRiver(
        canvas,
        center,
        radius,
        phase,
        Colors.white.withValues(alpha: 0.95),
      );
    } else {
      _ring(canvas, center, radius * 0.76, Colors.white.withValues(alpha: 0.55),
          radius * 0.018);
    }
    _softHighlight(canvas, center, radius, breathe);
  }

  void _paintGlassCloud(
    Canvas canvas,
    Offset center,
    double radius,
    double phase,
    double breathe,
  ) {
    // Improved glass-cloud orb: white glass highlight, pale blue
    // body and the custom seed colour at the rim; the white
    // particle ring and river turn clockwise over it.
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.42, -0.55),
          radius: 1.05,
          colors: <Color>[
            Colors.white.withValues(alpha: _lit ? 1 : 0.86),
            _hue(-52, 0.78, 0.86),
            _hue(-18, 0.66, 0.70),
            _seed,
          ],
          stops: const <double>[0, 0.42, 0.74, 1],
        ).createShader(Rect.fromCircle(center: center, radius: radius)),
    );
    _ring(
      canvas,
      center,
      radius * 0.94,
      Colors.white.withValues(alpha: _lit ? 0.72 : 0.42),
      radius * 0.016,
    );
    if (particlesEnabled && _lit) {
      _particleRing(
        canvas,
        center,
        radius * 0.80,
        phase,
        Colors.white.withValues(alpha: 0.94),
        count: 30,
        dotRadius: radius * 0.020,
      );
      _particleRiver(
        canvas,
        center,
        radius,
        phase,
        Colors.white.withValues(alpha: 0.96),
      );
    }
    _softHighlight(canvas, center, radius, breathe);
  }

  void _paintDeepSpace(
    Canvas canvas,
    Offset center,
    double radius,
    double phase,
    double breathe,
  ) {
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.45),
          colors: _lit
              ? <Color>[
                  _hue(-24, 0.58, 0.24),
                  const Color(0xFF17142E),
                  const Color(0xFF0B1026),
                ]
              : <Color>[
                  palette.surfaceMuted,
                  palette.borderStrong.withValues(alpha: 0.55),
                  palette.textMuted.withValues(alpha: 0.55),
                ],
          stops: const <double>[0, 0.58, 1],
        ).createShader(Rect.fromCircle(center: center, radius: radius)),
    );
    if (particlesEnabled && _lit) {
      _stars(canvas, center, radius, phase);
      _particleRing(
        canvas,
        center,
        radius * 0.84,
        phase,
        _accent.withValues(alpha: 0.92),
        count: 34,
        dotRadius: radius * 0.019,
      );
      _particleRing(
        canvas,
        center,
        radius * 0.68,
        phase,
        _warm.withValues(alpha: 0.88),
        count: 24,
        dotRadius: radius * 0.017,
      );
      _particleRiver(
        canvas,
        center,
        radius,
        phase,
        _accent.withValues(alpha: 0.92),
      );
    } else {
      _ring(canvas, center, radius * 0.84,
          _accent.withValues(alpha: _lit ? 0.55 : 0.28), radius * 0.016);
      _ring(canvas, center, radius * 0.68,
          _warm.withValues(alpha: _lit ? 0.45 : 0.22), radius * 0.014);
    }
    _softHighlight(canvas, center, radius, breathe, dark: true);
  }

  void _paintEarthRoute(
    Canvas canvas,
    Offset center,
    double radius,
    double phase,
    double breathe,
  ) {
    final double globe = radius * 0.94;
    canvas.drawCircle(
      center,
      globe,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.42, -0.52),
          colors: <Color>[
            Colors.white.withValues(alpha: _lit ? 0.98 : 0.84),
            _hue(-58, 0.74, 0.84),
            _hue(-92, 0.58, 0.66),
          ],
          stops: const <double>[0, 0.55, 1],
        ).createShader(Rect.fromCircle(center: center, radius: globe)),
    );

    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: center, radius: globe)),
    );
    final Paint grid = Paint()
      ..color = _accent.withValues(alpha: _lit ? 0.52 : 0.28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.2, radius * 0.014);
    // Meridians drift clockwise with the phase, like a slowly
    // turning globe; parallels stay put.
    for (int i = -1; i <= 1; i++) {
      final double shift =
          math.sin((phase + i / 5) * 2 * math.pi) * globe * 0.16;
      canvas.drawOval(
        Rect.fromCenter(
          center: center + Offset(shift, 0),
          width: globe * (0.46 + (i.abs() * 0.72)),
          height: globe * 2,
        ),
        grid,
      );
    }
    for (final double y in <double>[-0.52, 0, 0.52]) {
      canvas.drawLine(
        center + Offset(-globe, globe * y),
        center + Offset(globe, globe * y),
        grid,
      );
    }
    canvas.restore();

    _ring(
        canvas, center, globe, _accent.withValues(alpha: 0.62), radius * 0.018);
    if (particlesEnabled && _lit) {
      _particleRing(
        canvas,
        center,
        radius * 0.985,
        phase,
        _seed.withValues(alpha: 0.88),
        count: 28,
        dotRadius: radius * 0.018,
      );
      _routeArc(canvas, center, radius, phase, dashed: true);
    } else {
      _routeArc(canvas, center, radius, phase, dashed: false);
    }
    _softHighlight(canvas, center, radius, breathe);
  }

  void _paintMinimal(
    Canvas canvas,
    Offset center,
    double radius,
    double phase,
    double breathe,
  ) {
    canvas.drawCircle(
      center,
      radius * 0.96,
      Paint()
        ..color = Color.alphaBlend(
          palette.surface.withValues(alpha: 0.92),
          palette.backgroundRaised,
        ),
    );
    final List<(double, Color, double)> rings = <(double, Color, double)>[
      (
        radius * 0.94,
        (active ? palette.success : palette.borderStrong)
            .withValues(alpha: _lit ? 0.28 + 0.34 * breathe : 0.22),
        radius * 0.016,
      ),
      (
        radius * 0.80,
        _seed.withValues(alpha: _lit ? 0.58 : 0.30),
        radius * 0.020,
      ),
      (
        radius * 0.66,
        _accent.withValues(alpha: _lit ? 0.82 : 0.34),
        radius * 0.020,
      ),
    ];
    for (final (double r, Color color, double width) in rings) {
      _ring(canvas, center, r, color, width);
    }
    if (particlesEnabled && _lit) {
      _particleRing(
        canvas,
        center,
        radius * 0.80,
        phase,
        _seed.withValues(alpha: 0.92),
        count: 22,
        dotRadius: radius * 0.020,
      );
      final double angle = phase * 2 * math.pi - math.pi / 2;
      canvas.drawCircle(
        center +
            Offset(math.cos(angle) * radius * 0.80,
                math.sin(angle) * radius * 0.80),
        radius * 0.042,
        Paint()..color = busy ? palette.warning : _seed,
      );
    }
  }

  void _ring(
    Canvas canvas,
    Offset center,
    double radius,
    Color color,
    double width,
  ) {
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width,
    );
  }

  /// Dotted ring whose dots travel clockwise with [phase].
  void _particleRing(
    Canvas canvas,
    Offset center,
    double radius,
    double phase,
    Color color, {
    required int count,
    required double dotRadius,
  }) {
    final Paint paint = Paint()..color = color;
    for (int i = 0; i < count; i++) {
      final double angle = (phase + i / count) * 2 * math.pi;
      canvas.drawCircle(
        center + Offset(math.cos(angle) * radius, math.sin(angle) * radius),
        dotRadius,
        paint,
      );
    }
  }

  /// Particle river flowing left-to-right under the centre disc,
  /// matching the approved rainbow / glass-cloud designs.
  void _particleRiver(
    Canvas canvas,
    Offset center,
    double radius,
    double phase,
    Color color,
  ) {
    final Path path = _cachedDashPath(center, radius, false, () {
      return Path()
        ..moveTo(center.dx - radius * 0.78, center.dy + radius * 0.34)
        ..cubicTo(
          center.dx - radius * 0.42,
          center.dy - radius * 0.18,
          center.dx - radius * 0.08,
          center.dy + radius * 0.52,
          center.dx + radius * 0.28,
          center.dy + radius * 0.08,
        )
        ..cubicTo(
          center.dx + radius * 0.48,
          center.dy - radius * 0.18,
          center.dx + radius * 0.62,
          center.dy - radius * 0.04,
          center.dx + radius * 0.78,
          center.dy - radius * 0.20,
        );
    });
    _dashedPath(
      canvas,
      path,
      color,
      width: radius * 0.052,
      dash: radius * 0.018,
      gap: radius * 0.105,
      offset: phase * radius * 0.62,
    );
  }

  void _routeArc(
    Canvas canvas,
    Offset center,
    double radius,
    double phase, {
    required bool dashed,
  }) {
    final Path path = _cachedDashPath(center, radius, true, () {
      return Path()
        ..moveTo(center.dx - radius * 0.72, center.dy + radius * 0.30)
        ..quadraticBezierTo(
          center.dx - radius * 0.08,
          center.dy - radius * 0.92,
          center.dx + radius * 0.72,
          center.dy - radius * 0.42,
        );
    });
    if (dashed) {
      _dashedPath(
        canvas,
        path,
        _seed.withValues(alpha: 0.94),
        width: radius * 0.050,
        dash: radius * 0.020,
        gap: radius * 0.105,
        offset: phase * radius * 0.58,
      );
    } else {
      canvas.drawPath(
        path,
        Paint()
          ..color = _seed.withValues(alpha: _lit ? 0.72 : 0.36)
          ..style = PaintingStyle.stroke
          ..strokeWidth = radius * 0.030
          ..strokeCap = StrokeCap.round,
      );
    }
    for (final Offset point in <Offset>[
      center + Offset(-radius * 0.72, radius * 0.30),
      center + Offset(radius * 0.72, -radius * 0.42),
    ]) {
      canvas.drawCircle(
        point,
        radius * 0.045,
        Paint()..color = Colors.white.withValues(alpha: 0.95),
      );
      canvas.drawCircle(
        point,
        radius * 0.028,
        Paint()..color = _seed,
      );
    }
  }

  void _dashedPath(
    Canvas canvas,
    Path path,
    Color color, {
    required double width,
    required double dash,
    required double gap,
    required double offset,
  }) {
    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round;
    // Metrics for the cached dash path are computed once per
    // geometry; a different path object recomputes them.
    if (!identical(_dashPath, path)) {
      _dashPath = path;
      _dashMetrics = null;
    }
    _dashMetrics ??= path.computeMetrics().toList();
    for (final metric in _dashMetrics!) {
      double distance = -(offset % (dash + gap));
      while (distance < metric.length) {
        final double start = math.max(0, distance);
        final double end = math.min(metric.length, distance + dash);
        if (end > start) {
          canvas.drawPath(metric.extractPath(start, end), paint);
        }
        distance += dash + gap;
      }
    }
  }

  void _stars(Canvas canvas, Offset center, double radius, double phase) {
    final Paint paint = Paint()..color = Colors.white.withValues(alpha: 0.78);
    for (int i = 0; i < 26; i++) {
      final double angle = (i * 137.5 + phase * 18) * math.pi / 180;
      final double distance = radius * (0.42 + (i % 7) * 0.075);
      canvas.drawCircle(
        center + Offset(math.cos(angle) * distance, math.sin(angle) * distance),
        radius * (i % 5 == 0 ? 0.020 : 0.012),
        paint,
      );
    }
  }

  void _softHighlight(
    Canvas canvas,
    Offset center,
    double radius,
    double breathe, {
    bool dark = false,
  }) {
    canvas.drawOval(
      Rect.fromCenter(
        center: center + Offset(-radius * 0.34, -radius * 0.48),
        width: radius * 0.72,
        height: radius * 0.34,
      ),
      Paint()
        ..color = Colors.white.withValues(
          alpha: dark ? 0.08 + 0.04 * breathe : 0.20 + 0.08 * breathe,
        ),
    );
  }

  @override
  bool shouldRepaint(covariant _ConnectionOrbPainter oldDelegate) =>
      oldDelegate.palette != palette ||
      oldDelegate.style != style ||
      oldDelegate.seedColor != seedColor ||
      oldDelegate.particlesEnabled != particlesEnabled ||
      oldDelegate.active != active ||
      oldDelegate.busy != busy ||
      oldDelegate.animation != animation;
}
