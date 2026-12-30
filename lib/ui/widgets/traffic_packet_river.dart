import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../app/engine_controller.dart'
    show ActiveConnection, ConnectionSourceKind, TrafficPoint;
import '../pages/insights_page.dart' show DecisionKind;

/// 数据包河流 (packet river) for the home 流量与会话 card, plus the
/// pure counting / summarising helpers the card renders from.
///
/// 口径 notes (kept honest, never padded):
/// * Peak / average come from the same kernel sample history the
///   river draws; with no samples they are null, not a fake 0.
/// * 实时进出 counts one source only — [ActiveConnection] list the
///   caller passes in. 应用进入 counts `origin.kind == app` only
///   (SkyLane-internal, LAN-device and unidentified sources are
///   excluded), and the outbound buckets classify that same app
///   subset by outbound / outboundType, so left and right always
///   add up. 拦截 / DNS buckets exist in the counts but the card
///   only shows them when they really occur; unknown includes
///   connections whose outbound the kernel did not report and is
///   never guessed into proxy / direct.

/// Peak + average rates (Mbps) over the sampled history window.
class TrafficRateSummary {
  const TrafficRateSummary({
    required this.sampleCount,
    required this.peakDownloadMbps,
    required this.peakUploadMbps,
    required this.averageDownloadMbps,
    required this.averageUploadMbps,
  });

  final int sampleCount;
  final double peakDownloadMbps;
  final double peakUploadMbps;
  final double averageDownloadMbps;
  final double averageUploadMbps;

  bool get hasSamples => sampleCount > 0;
}

/// Summarises [points]; an empty history yields zeroes with
/// [TrafficRateSummary.hasSamples] false so the card can say
/// 等待采样 instead of printing a measured-looking 0.
TrafficRateSummary summarizeTrafficRates(List<TrafficPoint> points) {
  double peakDown = 0;
  double peakUp = 0;
  double sumDown = 0;
  double sumUp = 0;
  for (final TrafficPoint p in points) {
    final double down = TrafficPoint.sanitizeRateMbps(p.downloadMbps);
    final double up = TrafficPoint.sanitizeRateMbps(p.uploadMbps);
    peakDown = math.max(peakDown, down);
    peakUp = math.max(peakUp, up);
    sumDown += down;
    sumUp += up;
  }
  final int n = points.length;
  return TrafficRateSummary(
    sampleCount: n,
    peakDownloadMbps: peakDown,
    peakUploadMbps: peakUp,
    averageDownloadMbps: n == 0 ? 0 : sumDown / n,
    averageUploadMbps: n == 0 ? 0 : sumUp / n,
  );
}

/// 实时进出 counts from one active-connection snapshot.
class TrafficFlowCounts {
  const TrafficFlowCounts({
    required this.appTotal,
    required this.proxy,
    required this.direct,
    required this.unknown,
    required this.block,
    required this.dns,
    required this.activeTotal,
    required this.tcp,
    required this.udp,
    required this.otherNetwork,
  });

  /// 应用进入: live connections whose origin is a real app.
  final int appTotal;

  /// Outbound buckets over the same app subset. Their sum is
  /// always [appTotal].
  final int proxy;
  final int direct;

  /// Includes connections with no outbound reported by the kernel.
  final int unknown;
  final int block;
  final int dns;

  /// Every live connection (all origins), and its TCP / UDP split.
  final int activeTotal;
  final int tcp;
  final int udp;

  /// Live connections whose network is neither TCP nor UDP
  /// (including unreported), so TCP + UDP never silently
  /// under-counts [activeTotal].
  final int otherNetwork;

  int countOf(DecisionKind kind) => switch (kind) {
        DecisionKind.proxy => proxy,
        DecisionKind.direct => direct,
        DecisionKind.block => block,
        DecisionKind.dns => dns,
        DecisionKind.unknown => unknown,
      };
}

/// Decision bucket for one outbound, mirroring the 洞察 page's
/// classification (`_decisionKindOf` in insights_page.dart): keep
/// the two in sync so home counts and the insights filter the
/// tap lands on always agree.
DecisionKind trafficDecisionKindOf(String outbound, String outboundType) {
  final String type = outboundType.trim().toLowerCase();
  final String tag = outbound.trim();
  if (type == 'direct' || tag == 'direct') return DecisionKind.direct;
  if (type == 'block' || type == 'reject' || tag == 'block') {
    return DecisionKind.block;
  }
  if (type == 'dns' || tag == 'dns') return DecisionKind.dns;
  if (tag.isEmpty || tag == '未知出口') return DecisionKind.unknown;
  return DecisionKind.proxy;
}

/// Counts 实时进出 + 活跃连接 / TCP / UDP from [connections]
/// (the engine's `activeConnectionList`, one snapshot).
TrafficFlowCounts countTrafficFlow(List<ActiveConnection> connections) {
  int appTotal = 0;
  int proxy = 0;
  int direct = 0;
  int unknown = 0;
  int block = 0;
  int dns = 0;
  int tcp = 0;
  int udp = 0;
  int otherNetwork = 0;
  for (final ActiveConnection c in connections) {
    switch (c.network.trim().toLowerCase()) {
      case 'tcp':
        tcp++;
      case 'udp':
        udp++;
      default:
        otherNetwork++;
    }
    if (c.origin.kind != ConnectionSourceKind.app) continue;
    appTotal++;
    switch (trafficDecisionKindOf(c.outbound, c.outboundType)) {
      case DecisionKind.proxy:
        proxy++;
      case DecisionKind.direct:
        direct++;
      case DecisionKind.block:
        block++;
      case DecisionKind.dns:
        dns++;
      case DecisionKind.unknown:
        unknown++;
    }
  }
  return TrafficFlowCounts(
    appTotal: appTotal,
    proxy: proxy,
    direct: direct,
    unknown: unknown,
    block: block,
    dns: dns,
    activeTotal: connections.length,
    tcp: tcp,
    udp: udp,
    otherNetwork: otherNetwork,
  );
}

/// River palette: the panel is always dark (both themes), so the
/// stream colours are fixed bright tones that read on it.
abstract final class TrafficRiverColors {
  static const Color panelTop = Color(0xFF0D1830);
  static const Color panelBottom = Color(0xFF070D1C);
  static const Color download = Color(0xFF8B7CFF);
  static const Color upload = Color(0xFF37A7D8);
  static const Color textPrimary = Color(0xFFF2F7FF);
  static const Color textMuted = Color(0xFF9FB3CC);
  static const Color grid = Color(0x1FFFFFFF);

  /// Outbound bucket colours on the dark flow card.
  static const Color proxy = Color(0xFFA78BFA);
  static const Color direct = Color(0xFF60A5FA);
  static const Color block = Color(0xFFF87171);
  static const Color dns = Color(0xFFFBBF24);
  static const Color unknown = Color(0xFF94A3B8);
}

/// How many packets one lane draws for [bytesPerSecond]: 0 at a
/// true zero rate (or while disconnected — the caller passes 0),
/// then log-scaled so a trickle and a saturating download read
/// differently without the lane turning into confetti.
int packetCountForRate(int bytesPerSecond) {
  if (bytesPerSecond <= 0) return 0;
  final double mbps = bytesPerSecond * 8 / 1000000;
  final double scaled = 5 + 11 * (math.log(1 + mbps * 4) / math.ln10);
  return scaled.round().clamp(5, 46);
}

/// Lane flow speed in river-lengths per second for
/// [bytesPerSecond]: a gentle drift at a trickle, capped so a
/// fast download still reads as flowing packets, not a blur.
double packetRiverSpeed(int bytesPerSecond) {
  if (bytesPerSecond <= 0) return 0;
  final double mbps = bytesPerSecond * 8 / 1000000;
  final double scaled = 0.05 + 0.16 * (math.log(1 + mbps) / math.ln10);
  return scaled.clamp(0.05, 0.42);
}

/// The animated packet river: download stream below the centre
/// axis flowing left → right (into the device), upload stream
/// above it flowing right → left (out of the device), each lane's
/// depth following the sampled rate history and its packet
/// density / speed following the current rate.
///
/// Motion rules, same contract as the home ring:
/// * disconnected / off-tab ([active] false): ticker stopped,
///   lanes drawn dimmed and still;
/// * system reduced motion wins over everything: still frame;
/// * `homeAnimation == 'stopAfter'`: flows for a few seconds
///   after connecting (or after the card appears connected),
///   then rests; `'always'` keeps flowing while connected.
class TrafficPacketRiver extends StatelessWidget {
  const TrafficPacketRiver({
    super.key,
    required this.points,
    required this.downloadBps,
    required this.uploadBps,
    required this.connected,
    required this.homeAnimation,
    this.active = true,
  });

  final List<TrafficPoint> points;

  /// Current rates; the caller passes 0 while disconnected so a
  /// stale sample never animates a dead session.
  final int downloadBps;
  final int uploadBps;
  final bool connected;

  /// `AppSettings.homeAnimation`: `always` / `stopAfter`.
  final String homeAnimation;

  /// False while another tab is in front (IndexedStack).
  final bool active;

  @override
  Widget build(BuildContext context) {
    return _PacketPhase(
      connected: connected,
      homeAnimation: homeAnimation,
      active: active,
      speed: connected ? packetRiverSpeed(downloadBps) : 0,
      initialPhase: 0.18,
      builder: (BuildContext context, double downloadPhase) => _PacketPhase(
        connected: connected,
        homeAnimation: homeAnimation,
        active: active,
        speed: connected ? packetRiverSpeed(uploadBps) : 0,
        initialPhase: 0.62,
        builder: (BuildContext context, double uploadPhase) => RepaintBoundary(
          child: CustomPaint(
            painter: TrafficPacketRiverPainter(
              points: points,
              downloadBps: connected ? downloadBps : 0,
              uploadBps: connected ? uploadBps : 0,
              downloadPhase: downloadPhase,
              uploadPhase: uploadPhase,
              dimmed: !connected,
            ),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

/// One integrated packet phase with the shared home motion
/// contract: disconnected / off-tab / reduced-motion / rested
/// (`stopAfter` window elapsed) all freeze the phase where it
/// is; otherwise it advances at [speed] lengths per second, so
/// a live speed change never makes packets jump.
class _PacketPhase extends StatefulWidget {
  const _PacketPhase({
    required this.connected,
    required this.homeAnimation,
    required this.active,
    required this.speed,
    required this.initialPhase,
    required this.builder,
  });

  final bool connected;
  final String homeAnimation;
  final bool active;

  /// Phase advance per second; 0 freezes the stream.
  final double speed;
  final double initialPhase;
  final Widget Function(BuildContext context, double phase) builder;

  @override
  State<_PacketPhase> createState() => _PacketPhaseState();
}

class _PacketPhaseState extends State<_PacketPhase>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Timer? _stopTimer;
  Duration? _lastTick;
  bool _reduceMotion = false;
  bool _rested = false;
  late double _phase = widget.initialPhase;

  bool get _shouldFlow =>
      widget.connected &&
      widget.active &&
      !_reduceMotion &&
      !_rested &&
      widget.speed > 0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _syncMotion(restartRestWindow: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce != _reduceMotion) {
      _reduceMotion = reduce;
      _syncMotion(restartRestWindow: false);
    }
  }

  @override
  void didUpdateWidget(_PacketPhase oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool reconnected = widget.connected && !oldWidget.connected;
    final bool reactivated = widget.active && !oldWidget.active;
    final bool modeChanged = widget.homeAnimation != oldWidget.homeAnimation;
    if (reconnected || reactivated || modeChanged) {
      _rested = false;
    }
    _syncMotion(
      restartRestWindow: reconnected || reactivated || modeChanged,
    );
  }

  void _syncMotion({required bool restartRestWindow}) {
    if (restartRestWindow) {
      _stopTimer?.cancel();
      _stopTimer = null;
    }
    if (widget.connected &&
        widget.active &&
        !_reduceMotion &&
        widget.homeAnimation != 'always' &&
        !_rested) {
      // stopAfter: same few-seconds window as the home ring.
      // Only arm once per window — rate samples rebuild this
      // widget every couple of seconds and must not keep
      // pushing the rest moment out.
      _stopTimer ??= Timer(const Duration(seconds: 8), () {
        if (!mounted) return;
        setState(() => _rested = true);
        _syncMotion(restartRestWindow: false);
      });
    } else {
      _stopTimer?.cancel();
      _stopTimer = null;
    }
    if (_shouldFlow) {
      if (!_ticker.isActive) {
        _lastTick = null;
        _ticker.start();
      }
    } else if (_ticker.isActive) {
      _ticker.stop();
      _lastTick = null;
    }
  }

  void _onTick(Duration elapsed) {
    final Duration? last = _lastTick;
    _lastTick = elapsed;
    if (last == null || !mounted) return;
    final double dt = (elapsed - last).inMicroseconds / 1000000;
    if (dt <= 0 || dt > 0.5) return;
    setState(() {
      _phase = (_phase + dt * widget.speed) % 1;
    });
  }

  @override
  void dispose() {
    _stopTimer?.cancel();
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _phase);
}

/// Particle density for the 实时进出 stream: grows with the live
/// identified-app connection count and the current total rate;
/// 0 while disconnected or when no app connection is live (an
/// empty stream, not decorative fake packets).
int flowParticleCount({
  required int appTotal,
  required int totalBps,
  required bool connected,
}) {
  if (!connected || appTotal <= 0) return 0;
  final int scaled = 8 + appTotal * 2 + packetCountForRate(totalBps) ~/ 3;
  return scaled.clamp(8, 52);
}

/// 实时进出 stream speed: rate-driven, with a connection-count
/// lift so many live connections visibly move faster even at a
/// modest byte rate.
double flowParticleSpeed({
  required int appTotal,
  required int totalBps,
  required bool connected,
}) {
  if (!connected || appTotal <= 0) return 0;
  final double base = totalBps > 0 ? packetRiverSpeed(totalBps) : 0.06;
  return (base + math.min(0.18, appTotal * 0.012)).clamp(0.06, 0.55);
}

/// Colour of one outbound bucket on the dark flow card; shared
/// by the stream particles, the segmented share bar and the
/// bucket rows so a colour always means the same decision.
Color trafficDecisionColor(DecisionKind kind) => switch (kind) {
      DecisionKind.proxy => TrafficRiverColors.proxy,
      DecisionKind.direct => TrafficRiverColors.direct,
      DecisionKind.block => TrafficRiverColors.block,
      DecisionKind.dns => TrafficRiverColors.dns,
      DecisionKind.unknown => TrafficRiverColors.unknown,
    };

/// Bidirectional particles between 应用进入 and 代理出去,
/// matching the approved graphic: a cyan stream curves left →
/// right across the top, a pink stream curves right → left
/// across the bottom, and a yellow core pulses in the middle.
/// Density and speed follow the live connection count and rate;
/// motion follows the same homeAnimation / reduced-motion /
/// disconnected contract as the packet river.
class TrafficFlowParticles extends StatelessWidget {
  const TrafficFlowParticles({
    super.key,
    required this.flow,
    required this.totalBps,
    required this.connected,
    required this.homeAnimation,
    this.active = true,
  });

  final TrafficFlowCounts flow;
  final int totalBps;
  final bool connected;
  final String homeAnimation;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return _PacketPhase(
      connected: connected,
      homeAnimation: homeAnimation,
      active: active,
      speed: flowParticleSpeed(
        appTotal: flow.appTotal,
        totalBps: totalBps,
        connected: connected,
      ),
      initialPhase: 0.08,
      builder: (BuildContext context, double phase) => RepaintBoundary(
        child: CustomPaint(
          painter: TrafficFlowParticlesPainter(
            flow: flow,
            totalBps: connected ? totalBps : 0,
            phase: phase,
            dimmed: !connected,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class TrafficFlowParticlesPainter extends CustomPainter {
  const TrafficFlowParticlesPainter({
    required this.flow,
    required this.totalBps,
    required this.phase,
    required this.dimmed,
  });

  final TrafficFlowCounts flow;
  final int totalBps;
  final double phase;
  final bool dimmed;

  static const Color _cyan = Color(0xFF7EE0FF);
  static const Color _pink = Color(0xFFFF8FAB);
  static const Color _core = Color(0xFFFFD166);

  Offset _lanePoint(Size size, double t, {required bool top}) {
    final double x = 4 + t * math.max(0, size.width - 8);
    final double base = top ? size.height * 0.30 : size.height * 0.70;
    final double wave = math.sin(t * math.pi) * size.height * 0.16;
    return Offset(x, top ? base - wave : base + wave);
  }

  void _paintLane(
    Canvas canvas,
    Size size, {
    required bool top,
    required Color color,
    required double alpha,
    required int count,
  }) {
    final Path path = Path();
    for (int i = 0; i <= 24; i++) {
      final Offset point = _lanePoint(size, i / 24, top: top);
      if (i == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color.withValues(alpha: 0.28 * alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
    for (int i = 0; i < count; i++) {
      final double slot = (i + 0.5) / count;
      final double moving = top ? slot + phase : slot - phase;
      final double t = moving - moving.floorToDouble();
      final Offset point = _lanePoint(size, t, top: top);
      final double radius = 2.2 + ((i * 23) % 10) / 10 * 1.5;
      canvas.drawCircle(
        point,
        radius * 2.4,
        Paint()..color = color.withValues(alpha: 0.16 * alpha),
      );
      canvas.drawCircle(
        point,
        radius,
        Paint()..color = color.withValues(alpha: 0.95 * alpha),
      );
      canvas.drawCircle(
        point,
        radius * 0.42,
        Paint()..color = Colors.white.withValues(alpha: 0.92 * alpha),
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    try {
      final double alpha = dimmed ? 0.35 : 1;
      final int count = flowParticleCount(
        appTotal: flow.appTotal,
        totalBps: totalBps,
        connected: !dimmed,
      );
      final int laneCount = count == 0 ? 0 : math.max(4, count ~/ 2);
      _paintLane(
        canvas,
        size,
        top: true,
        color: _cyan,
        alpha: alpha,
        count: laneCount,
      );
      _paintLane(
        canvas,
        size,
        top: false,
        color: _pink,
        alpha: alpha,
        count: laneCount,
      );
      final double pulse = 1 + math.sin(phase * math.pi * 2) * 0.18;
      final Offset center = Offset(size.width / 2, size.height / 2);
      canvas.drawCircle(
        center,
        13 * pulse,
        Paint()..color = _core.withValues(alpha: 0.18 * alpha),
      );
      canvas.drawCircle(
        center,
        7 * pulse,
        Paint()..color = _core.withValues(alpha: alpha),
      );
    } finally {
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant TrafficFlowParticlesPainter oldDelegate) {
    return oldDelegate.phase != phase ||
        oldDelegate.totalBps != totalBps ||
        oldDelegate.dimmed != dimmed ||
        oldDelegate.flow.appTotal != flow.appTotal ||
        oldDelegate.flow.proxy != flow.proxy ||
        oldDelegate.flow.direct != flow.direct ||
        oldDelegate.flow.unknown != flow.unknown ||
        oldDelegate.flow.block != flow.block ||
        oldDelegate.flow.dns != flow.dns;
  }
}

/// Lane geometry for one direction: offsets along the lane curve,
/// guaranteed inside [size] (rates sanitised, y clamped, the
/// painter also clips). Download hangs below the centre axis,
/// upload rises above it; depth is the rate relative to the
/// window maximum. Fewer than two samples draw a flat lane at
/// the current rate so a just-connected card still shows its
/// streams instead of an empty box.
List<Offset> trafficRiverOffsets(
  List<TrafficPoint> points,
  Size size, {
  required bool download,
  required int currentBps,
}) {
  if (size.isEmpty) return const <Offset>[];
  double rateOf(TrafficPoint p) => TrafficPoint.sanitizeRateMbps(
        download ? p.downloadMbps : p.uploadMbps,
      );
  double maxValue = math.max(0.5, currentBps * 8 / 1000000);
  for (final TrafficPoint p in points) {
    maxValue = math.max(
      maxValue,
      math.max(
        TrafficPoint.sanitizeRateMbps(p.downloadMbps),
        TrafficPoint.sanitizeRateMbps(p.uploadMbps),
      ),
    );
  }
  final double centreY = size.height * 0.52;
  final double depth = size.height * 0.36;
  double yFor(double mbps) {
    final double t = (mbps / maxValue).clamp(0, 1);
    final double y =
        download ? centreY + 5 + t * depth : centreY - 5 - t * depth;
    return y.clamp(3, math.max(3, size.height - 3));
  }

  if (points.length < 2) {
    final double y = yFor(currentBps * 8 / 1000000);
    return <Offset>[Offset(0, y), Offset(size.width, y)];
  }
  return <Offset>[
    for (int i = 0; i < points.length; i++)
      Offset(
        (size.width * i / (points.length - 1)).clamp(0, size.width),
        yFor(rateOf(points[i])),
      ),
  ];
}

class TrafficPacketRiverPainter extends CustomPainter {
  const TrafficPacketRiverPainter({
    required this.points,
    required this.downloadBps,
    required this.uploadBps,
    required this.downloadPhase,
    required this.uploadPhase,
    required this.dimmed,
  });

  final List<TrafficPoint> points;
  final int downloadBps;
  final int uploadBps;
  final double downloadPhase;
  final double uploadPhase;
  final bool dimmed;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(14)),
    );
    try {
      final double alpha = dimmed ? 0.32 : 1;
      // Centre axis the two streams hang from / rise to.
      _paintLane(
        canvas,
        size,
        download: true,
        bps: downloadBps,
        phase: downloadPhase,
        color: TrafficRiverColors.download,
        alpha: alpha,
      );
      _paintLane(
        canvas,
        size,
        download: false,
        bps: uploadBps,
        phase: uploadPhase,
        color: TrafficRiverColors.upload,
        alpha: alpha,
      );
    } finally {
      canvas.restore();
    }
  }

  void _paintLane(
    Canvas canvas,
    Size size, {
    required bool download,
    required int bps,
    required double phase,
    required Color color,
    required double alpha,
  }) {
    final List<Offset> offsets = trafficRiverOffsets(
      points,
      size,
      download: download,
      currentBps: bps,
    );
    if (offsets.length < 2) return;
    final Path curve = _smoothPath(offsets);
    final double centreY = size.height * 0.52;
    // Fill between the lane and the centre axis: the river body.
    final Path body = Path.from(curve)
      ..lineTo(size.width, centreY)
      ..lineTo(0, centreY)
      ..close();
    canvas.drawPath(
      body,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, download ? centreY : 0),
          Offset(0, download ? size.height : centreY),
          <Color>[
            color.withValues(alpha: 0.05 * alpha),
            color.withValues(alpha: 0.30 * alpha),
          ],
        ),
    );
    canvas.drawPath(
      curve,
      Paint()
        ..color = color.withValues(alpha: 0.9 * alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    final int count = packetCountForRate(bps);
    if (count == 0) return;
    final List<ui.PathMetric> metrics = curve.computeMetrics().toList();
    if (metrics.isEmpty) return;
    final ui.PathMetric metric = metrics.first;
    if (metric.length <= 0) return;
    for (int i = 0; i < count; i++) {
      // Deterministic pseudo-random spread: stable per packet,
      // no flicker between frames. Download packets travel
      // left → right, upload packets right → left.
      final double slot = (i + 0.5) / count;
      final double jitter = ((i * 37) % 13) / 13 * 0.6 / count;
      double t = (slot + jitter + phase) % 1;
      if (!download) t = 1 - t;
      final ui.Tangent? tangent = metric.getTangentForOffset(t * metric.length);
      if (tangent == null) continue;
      final double wobble = math.sin((i * 2.39) + phase * math.pi * 4) * 2.4;
      final Offset centre = tangent.position + Offset(0, wobble);
      final double radius = 1.6 + ((i * 29) % 10) / 10 * 2.2;
      canvas.drawCircle(
        centre,
        radius * 2.6,
        Paint()..color = color.withValues(alpha: 0.16 * alpha),
      );
      canvas.drawCircle(
        centre,
        radius,
        Paint()..color = color.withValues(alpha: 0.95 * alpha),
      );
      canvas.drawCircle(
        centre,
        radius * 0.45,
        Paint()..color = Colors.white.withValues(alpha: 0.9 * alpha),
      );
    }
  }

  Path _smoothPath(List<Offset> offsets) {
    final Path path = Path()..moveTo(offsets.first.dx, offsets.first.dy);
    if (offsets.length == 2) {
      path.lineTo(offsets.last.dx, offsets.last.dy);
      return path;
    }
    for (int i = 0; i < offsets.length - 1; i++) {
      final Offset mid = Offset(
        (offsets[i].dx + offsets[i + 1].dx) / 2,
        (offsets[i].dy + offsets[i + 1].dy) / 2,
      );
      if (i == 0) {
        path.lineTo(mid.dx, mid.dy);
      } else {
        path.quadraticBezierTo(
          offsets[i].dx,
          offsets[i].dy,
          mid.dx,
          mid.dy,
        );
      }
    }
    path.lineTo(offsets.last.dx, offsets.last.dy);
    return path;
  }

  @override
  bool shouldRepaint(covariant TrafficPacketRiverPainter oldDelegate) {
    if (oldDelegate.downloadBps != downloadBps ||
        oldDelegate.uploadBps != uploadBps ||
        oldDelegate.downloadPhase != downloadPhase ||
        oldDelegate.uploadPhase != uploadPhase ||
        oldDelegate.dimmed != dimmed) {
      return true;
    }
    final List<TrafficPoint> old = oldDelegate.points;
    if (old.length != points.length) return true;
    for (int i = 0; i < points.length; i++) {
      if (!identical(old[i], points[i])) return true;
    }
    return false;
  }
}
