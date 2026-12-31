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

/// Fixed log scale for every rate-driven visual (river density /
/// speed / curve depth, 实时进出 density / speed / core pulse):
/// 0.05 Mbps anchor, 100 Mbps top, so
/// `norm = log1p(Mbps / 0.05) / log1p(100 / 0.05)` clamped 0–1.
/// The scale never depends on the sampled window, so a past peak
/// cannot flatten the current trickle (the old window-max curve
/// did exactly that), and each decade step moves the visuals by
/// a clearly visible amount: 10 KB/s → norm ≈ 0.13,
/// 100 KB/s ≈ 0.38, 1 MB/s ≈ 0.67, 10 MB/s ≈ 0.98.
double trafficRateNorm(double mbps) {
  if (!(mbps > 0)) return 0; // zero, negative and NaN all rest.
  final double norm = math.log(1 + mbps / 0.05) / math.log(1 + 100 / 0.05);
  return norm.clamp(0, 1);
}

/// [trafficRateNorm] for a byte rate; fractional rates are the
/// exponentially smoothed value the animation actually runs on.
double trafficRateNormForBps(num bytesPerSecond) =>
    trafficRateNorm(bytesPerSecond * 8 / 1000000);

/// How many packets one river lane draws for [bytesPerSecond]:
/// 0 at a true zero rate (or while disconnected — the caller
/// passes 0), otherwise `4 + 36 * norm`, so 10 KB/s draws ≈ 9,
/// 100 KB/s ≈ 18, 1 MB/s ≈ 28 and 10 MB/s ≈ 39.
int packetCountForRate(num bytesPerSecond) {
  if (!(bytesPerSecond > 0)) return 0;
  return (4 + 36 * trafficRateNormForBps(bytesPerSecond)).round().clamp(4, 40);
}

/// Lane flow speed in river-lengths per second for
/// [bytesPerSecond]: `0.08 + 0.55 * norm` (≈ 0.15 at 10 KB/s,
/// 0.29 at 100 KB/s, 0.45 at 1 MB/s, 0.62 at 10 MB/s), 0 only
/// at a true zero rate. The animation feeds this the smoothed
/// rate, so an instantaneous 0 sample decays the speed instead
/// of stopping the stream dead.
double packetRiverSpeed(num bytesPerSecond) {
  if (!(bytesPerSecond > 0)) return 0;
  return 0.08 + 0.55 * trafficRateNormForBps(bytesPerSecond);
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
/// * while the home list is scrolling: ticker stopped, lanes
///   frozen (only the connection orb keeps animating), resuming
///   with no phase jump when scrolling ends;
/// * system reduced motion wins over everything: still frame;
/// * `homeAnimation == 'stopAfter'`: flows for a few seconds
///   after connecting (or after the card appears connected),
///   then rests, and wakes for another window when the real
///   rate changes markedly; `'always'` (the default) keeps
///   flowing while connected.
/// Density and speed run on an exponentially smoothed rate
/// (time constant ≈ 0.7 s), so one instantaneous 0 sample
/// decays the stream instead of stopping it dead.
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
    // One merged ticker drives both lanes (animation budget):
    // a frame rebuilds this card's painter once, not once per
    // lane. Per-lane rest / wake semantics are kept inside
    // _PacketPhase, so the graphic and motion are unchanged.
    return _PacketPhase(
      connected: connected,
      homeAnimation: homeAnimation,
      active: active,
      lanes: <_PacketLane>[
        _PacketLane(
          targetBps: connected ? downloadBps.toDouble() : 0,
          speedForBps: packetRiverSpeed,
          initialPhase: 0.18,
        ),
        _PacketLane(
          targetBps: connected ? uploadBps.toDouble() : 0,
          speedForBps: packetRiverSpeed,
          initialPhase: 0.62,
        ),
      ],
      builder:
          (BuildContext context, List<double> phases, List<double> smoothed) =>
              RepaintBoundary(
        child: CustomPaint(
          painter: TrafficPacketRiverPainter(
            points: points,
            downloadBps: connected ? smoothed[0] : 0,
            uploadBps: connected ? smoothed[1] : 0,
            downloadPhase: phases[0],
            uploadPhase: phases[1],
            dimmed: !connected,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

/// One lane of a [_PacketPhase]: its latest real rate sample,
/// the phase speed that sample maps to, and where its phase
/// starts.
class _PacketLane {
  const _PacketLane({
    required this.targetBps,
    required this.speedForBps,
    required this.initialPhase,
  });

  /// Latest real rate sample (bytes/s); 0 while disconnected.
  final double targetBps;

  /// Phase advance per second for a smoothed rate; may stay
  /// positive at 0 for an idle drift (实时进出 with live
  /// connections but no bytes), 0 freezes the stream.
  final double Function(double smoothedBps) speedForBps;
  final double initialPhase;
}

/// Integrated packet phases + exponentially smoothed rates for
/// one or more lanes, driven by a single merged ticker (the
/// river's download + upload lanes share it, so a frame costs
/// one setState / painter rebuild, not one per lane), with the
/// shared home motion contract: disconnected / off-tab /
/// reduced-motion / rested (`stopAfter` window elapsed) all
/// freeze a lane's phase where it is; otherwise the smoothed
/// rate chases the lane's target with a ≈ 0.7 s time constant
/// and the phase advances at `speedForBps(smoothed)`, so a
/// live rate change — including an instantaneous 0 sample —
/// eases density and speed instead of stopping the stream
/// dead or making packets jump. A rested `stopAfter` lane
/// wakes for another window when its real rate moves markedly
/// (norm shift ≥ 0.15, roughly a ×3 rate change); small sample
/// jitter never keeps it awake. Rest / wake stay per lane,
/// exactly as when each lane had its own ticker.
///
/// Scroll budget: while the nearest enclosing [Scrollable] is
/// scrolling (drag or ballistic), the ticker stops and every
/// lane freezes — home scrolling then only animates the
/// connection orb, which is driven elsewhere. The `stopAfter`
/// rest window is also paused while scrolling, so a long
/// scroll cannot silently rest the stream; scrolling end
/// resumes flow (and re-arms the window) with no phase jump,
/// because the tick clock restarts on resume.
class _PacketPhase extends StatefulWidget {
  const _PacketPhase({
    required this.connected,
    required this.homeAnimation,
    required this.active,
    required this.lanes,
    required this.builder,
  });

  final bool connected;
  final String homeAnimation;
  final bool active;
  final List<_PacketLane> lanes;
  final Widget Function(
    BuildContext context,
    List<double> phases,
    List<double> smoothedBps,
  ) builder;

  @override
  State<_PacketPhase> createState() => _PacketPhaseState();
}

class _PacketPhaseState extends State<_PacketPhase>
    with SingleTickerProviderStateMixin {
  /// Smoothing time constant: most of a rate step lands within
  /// about two seconds, one 0 sample only dents the stream.
  static const double _tauSeconds = 0.7;

  /// Below this the decayed tail is invisible; snap to a true
  /// rest instead of drifting at the speed floor for seconds.
  static const double _restBps = 2048;

  /// Norm shift that counts as a marked real-rate change and
  /// wakes a rested `stopAfter` stream.
  static const double _wakeNormShift = 0.15;

  late final Ticker _ticker;
  final List<Timer?> _stopTimers = <Timer?>[];
  Duration? _lastTick;
  bool _reduceMotion = false;

  /// Nearest enclosing scroll position, for the scroll pause.
  ScrollPosition? _scrollPosition;
  bool _scrolling = false;

  final List<bool> _rested = <bool>[];

  /// Rate when each lane rested; wake compares against it, so
  /// slow drift across many samples still wakes eventually.
  final List<double> _restedBps = <double>[];
  final List<double> _phases = <double>[];

  /// Starts at the first real sample: a card that appears
  /// already connected shows its real density at once, only
  /// later changes are smoothed.
  final List<double> _smoothedBps = <double>[];

  @override
  void initState() {
    super.initState();
    for (final _PacketLane lane in widget.lanes) {
      _stopTimers.add(null);
      _rested.add(false);
      _restedBps.add(0);
      _phases.add(lane.initialPhase);
      _smoothedBps.add(lane.targetBps);
    }
    _ticker = createTicker(_onTick);
    _syncMotion(restartRestWindow: true);
  }

  bool _laneHasMotion(int i) =>
      widget.lanes[i].targetBps > 0 ||
      _smoothedBps[i] > _restBps ||
      widget.lanes[i].speedForBps(_smoothedBps[i]) > 0;

  bool _laneShouldFlow(int i) =>
      widget.connected &&
      widget.active &&
      !_reduceMotion &&
      !_scrolling &&
      !_rested[i] &&
      _laneHasMotion(i);

  bool get _shouldFlow {
    for (int i = 0; i < widget.lanes.length; i++) {
      if (_laneShouldFlow(i)) return true;
    }
    return false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce != _reduceMotion) {
      _reduceMotion = reduce;
      if (reduce) {
        // Still frame, but a representative one: density from
        // the real current rate, not a half-decayed tail.
        for (int i = 0; i < widget.lanes.length; i++) {
          _smoothedBps[i] = widget.lanes[i].targetBps;
        }
      }
      _syncMotion(restartRestWindow: false);
    }
    // Scroll pause: follow the nearest enclosing scrollable.
    // maybeOf registers a dependency, so a reparent into a
    // different scrollable re-attaches here.
    final ScrollPosition? position = Scrollable.maybeOf(context)?.position;
    if (!identical(position, _scrollPosition)) {
      _scrollPosition?.isScrollingNotifier.removeListener(_onScrollChanged);
      _scrollPosition = position;
      _scrolling = position?.isScrollingNotifier.value ?? false;
      position?.isScrollingNotifier.addListener(_onScrollChanged);
      _syncMotion(restartRestWindow: false);
    }
  }

  void _onScrollChanged() {
    if (!mounted) return;
    final bool scrolling = _scrollPosition?.isScrollingNotifier.value ?? false;
    if (scrolling == _scrolling) return;
    _scrolling = scrolling;
    // Freeze on scroll start, resume (and re-arm the stopAfter
    // window) on scroll end. No setState: the frozen frame is
    // already painted, and the resume tick repaints.
    _syncMotion(restartRestWindow: false);
  }

  @override
  void didUpdateWidget(_PacketPhase oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool reconnected = widget.connected && !oldWidget.connected;
    final bool reactivated = widget.active && !oldWidget.active;
    final bool modeChanged = widget.homeAnimation != oldWidget.homeAnimation;
    if (!widget.connected) {
      // No stale tail across a disconnect: the dimmed still
      // frame and the next session both start clean.
      for (int i = 0; i < widget.lanes.length; i++) {
        _smoothedBps[i] = 0;
        _rested[i] = false;
      }
    } else if (reconnected) {
      for (int i = 0; i < widget.lanes.length; i++) {
        _smoothedBps[i] = widget.lanes[i].targetBps;
        _rested[i] = false;
      }
    }
    if (reactivated || modeChanged) {
      for (int i = 0; i < _rested.length; i++) {
        _rested[i] = false;
      }
    }
    bool woke = false;
    if (widget.active && !_reduceMotion) {
      for (int i = 0; i < widget.lanes.length; i++) {
        if (_rested[i] &&
            (trafficRateNormForBps(widget.lanes[i].targetBps) -
                        trafficRateNormForBps(_restedBps[i]))
                    .abs() >=
                _wakeNormShift) {
          // Marked real-rate change wakes a rested stopAfter
          // lane for one more window; reduced motion and
          // disconnected still win over the wake. While
          // scrolling the lane stays frozen until scroll end.
          _rested[i] = false;
          _stopTimers[i]?.cancel();
          _stopTimers[i] = null;
          woke = true;
        }
      }
    }
    if (woke) {
      _syncMotion(restartRestWindow: false);
      return;
    }
    if (_reduceMotion) {
      for (int i = 0; i < widget.lanes.length; i++) {
        _smoothedBps[i] = widget.lanes[i].targetBps;
      }
    }
    _syncMotion(
      restartRestWindow: reconnected || reactivated || modeChanged,
    );
  }

  void _syncMotion({required bool restartRestWindow}) {
    for (int i = 0; i < widget.lanes.length; i++) {
      if (restartRestWindow) {
        _stopTimers[i]?.cancel();
        _stopTimers[i] = null;
      }
      if (widget.connected &&
          widget.active &&
          !_reduceMotion &&
          !_scrolling &&
          widget.homeAnimation != 'always' &&
          !_rested[i]) {
        // stopAfter: same few-seconds window as the home ring.
        // Only arm once per window — rate samples rebuild this
        // widget every couple of seconds and must not keep
        // pushing the rest moment out. Scrolling pauses the
        // window (timer cancelled above by the else branch on
        // the scroll-start sync, re-armed on scroll end).
        _stopTimers[i] ??= Timer(const Duration(seconds: 8), () {
          if (!mounted) return;
          setState(() {
            _rested[i] = true;
            _restedBps[i] = widget.lanes[i].targetBps;
          });
          _syncMotion(restartRestWindow: false);
        });
      } else {
        _stopTimers[i]?.cancel();
        _stopTimers[i] = null;
      }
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
    final double rawDt = (elapsed - last).inMicroseconds / 1000000;
    if (rawDt <= 0) return;
    // Cap one step so a long jank / paused frame cannot jump
    // the phase; ordinary frames are far below the cap.
    final double dt = math.min(rawDt, 2);
    setState(() {
      final double k = 1 - math.exp(-dt / _tauSeconds);
      for (int i = 0; i < widget.lanes.length; i++) {
        if (!_laneShouldFlow(i)) continue;
        final _PacketLane lane = widget.lanes[i];
        _smoothedBps[i] += (lane.targetBps - _smoothedBps[i]) * k;
        if (lane.targetBps <= 0 && _smoothedBps[i] <= _restBps) {
          _smoothedBps[i] = 0;
        }
        final double speed = lane.speedForBps(_smoothedBps[i]);
        if (speed > 0) {
          _phases[i] = (_phases[i] + dt * speed) % 1;
        }
      }
    });
    if (!_shouldFlow) {
      // Every lane decayed to a true rest (or idle drift
      // ended): stop ticking until a new sample rebuilds with
      // motion.
      _syncMotion(restartRestWindow: false);
    }
  }

  @override
  void dispose() {
    _scrollPosition?.isScrollingNotifier.removeListener(_onScrollChanged);
    for (final Timer? timer in _stopTimers) {
      timer?.cancel();
    }
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _phases, _smoothedBps);
}

/// Particle density for the 实时进出 stream (both lanes):
/// the real total rate dominates — `6 + 30 * norm` — and live
/// identified-app connections only add up to 10, so even with
/// 20 app connections the density still visibly follows the
/// rate instead of saturating on connection count alone.
/// 0 while disconnected, and 0 when there is neither an app
/// connection nor any byte flow (an empty stream, not
/// decorative fake packets); appTotal 0 with real bytes still
/// flows, as unknown-grey particles (see [flowParticleKinds]).
int flowParticleCount({
  required int appTotal,
  required num totalBps,
  required bool connected,
}) {
  if (!connected) return 0;
  if (appTotal <= 0 && !(totalBps > 0)) return 0;
  final double scaled =
      6 + 30 * trafficRateNormForBps(totalBps) + math.min(10, appTotal);
  return scaled.round().clamp(6, 46);
}

/// 实时进出 stream speed: the same rate mapping as the river,
/// with a small connection-count lift capped at ≈ 0.08 so many
/// live connections move a little faster without drowning the
/// rate signal. Live connections with no bytes drift slowly;
/// bytes with no identified app still flow at the rate speed.
double flowParticleSpeed({
  required int appTotal,
  required num totalBps,
  required bool connected,
}) {
  if (!connected) return 0;
  if (appTotal <= 0 && !(totalBps > 0)) return 0;
  final double base = totalBps > 0 ? packetRiverSpeed(totalBps) : 0.05;
  return base + math.min(0.08, math.max(0, appTotal) * 0.004);
}

/// Per-lane particle cap for a stream [width] wide: at the
/// card's 92 px lane at most 14 particles, so density grows
/// by rate without turning into a solid bead curtain; wider
/// lanes may carry more, narrow ones fewer.
int flowLaneParticleCap(double width) {
  if (!(width > 0)) return 0;
  return (width / 6.5).floor().clamp(4, 24);
}

/// Decision kind of each of [count] stream particles, split by
/// the real outbound proportions in [flow] (largest-remainder
/// allocation, interleaved so colours spread along the lane
/// instead of clustering). With no identified app connection
/// every particle is unknown — the bytes are real, their
/// outbound is not guessed.
List<DecisionKind> flowParticleKinds(TrafficFlowCounts flow, int count) {
  if (count <= 0) return const <DecisionKind>[];
  if (flow.appTotal <= 0) {
    return List<DecisionKind>.filled(count, DecisionKind.unknown);
  }
  const List<DecisionKind> kinds = DecisionKind.values;
  final Map<DecisionKind, int> assigned = <DecisionKind, int>{
    for (final DecisionKind k in kinds) k: 0,
  };
  final List<DecisionKind> result = <DecisionKind>[];
  for (int i = 0; i < count; i++) {
    // Pick the kind furthest behind its proportional share of
    // the particles placed so far (ties keep enum order).
    DecisionKind best = kinds.first;
    double bestDeficit = double.negativeInfinity;
    for (final DecisionKind k in kinds) {
      final double share = flow.countOf(k) / flow.appTotal;
      final double deficit = share * (i + 1) - assigned[k]!;
      if (deficit > bestDeficit) {
        bestDeficit = deficit;
        best = k;
      }
    }
    assigned[best] = assigned[best]! + 1;
    result.add(best);
  }
  return result;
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
/// matching the approved graphic: one stream curves left →
/// right across the top, one curves right → left across the
/// bottom, and a yellow core pulses in the middle. Particle
/// colours follow the real proxy / direct / unknown / block /
/// dns proportions; density, speed and the core pulse follow
/// the smoothed total rate (connections only lift them a
/// little). Motion follows the same homeAnimation /
/// reduced-motion / disconnected contract as the packet river,
/// including the marked-rate-change wake in `stopAfter`.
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
      lanes: <_PacketLane>[
        _PacketLane(
          targetBps: connected ? totalBps.toDouble() : 0,
          speedForBps: (double smoothedBps) => flowParticleSpeed(
            appTotal: flow.appTotal,
            totalBps: smoothedBps,
            connected: connected,
          ),
          initialPhase: 0.08,
        ),
      ],
      builder:
          (BuildContext context, List<double> phases, List<double> smoothed) =>
              RepaintBoundary(
        child: CustomPaint(
          painter: TrafficFlowParticlesPainter(
            flow: flow,
            totalBps: connected ? smoothed[0] : 0,
            phase: phases[0],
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

  /// Smoothed total rate (bytes/s) the density / core pulse
  /// run on; 0 while disconnected.
  final double totalBps;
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

  /// One direction lane: a faint guide curve (cyan in, pink
  /// back) carrying particles coloured by their real decision
  /// kind, so colour always means the outbound bucket.
  void _paintLane(
    Canvas canvas,
    Size size, {
    required bool top,
    required Color guideColor,
    required double alpha,
    required List<DecisionKind> kinds,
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
        ..color = guideColor.withValues(alpha: 0.22 * alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round,
    );
    final int count = kinds.length;
    // Paints are hoisted out of the particle loop and recoloured
    // in place: a frame allocates three Paints per lane, not
    // three per particle. Colours / radii are unchanged.
    final Paint glowPaint = Paint();
    final Paint corePaint = Paint();
    final Paint highlightPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.9 * alpha);
    for (int i = 0; i < count; i++) {
      final double slot = (i + 0.5) / count;
      final double moving = top ? slot + phase : slot - phase;
      final double t = moving - moving.floorToDouble();
      final Offset point = _lanePoint(size, t, top: top);
      final Color color = trafficDecisionColor(kinds[i]);
      final double radius = 1.4 + ((i * 23) % 10) / 10 * 0.9;
      glowPaint.color = color.withValues(alpha: 0.12 * alpha);
      canvas.drawCircle(point, radius * 1.8, glowPaint);
      corePaint.color = color.withValues(alpha: 0.95 * alpha);
      canvas.drawCircle(point, radius, corePaint);
      canvas.drawCircle(point, radius * 0.42, highlightPaint);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    try {
      final double alpha = dimmed ? 0.6 : 1;
      final int count = flowParticleCount(
        appTotal: flow.appTotal,
        totalBps: totalBps,
        connected: !dimmed,
      );
      final int laneCount = count == 0
          ? 0
          : math.min(flowLaneParticleCap(size.width), (count + 1) ~/ 2);
      // Both lanes carry the same decision-kind split; allocate
      // it once per paint, not once per lane.
      final List<DecisionKind> kinds = flowParticleKinds(flow, laneCount);
      _paintLane(
        canvas,
        size,
        top: true,
        guideColor: _cyan,
        alpha: alpha,
        kinds: kinds,
      );
      _paintLane(
        canvas,
        size,
        top: false,
        guideColor: _pink,
        alpha: alpha,
        kinds: kinds,
      );
      // Yellow core: size, pulse depth and glow all follow the
      // rate norm, so a trickle barely breathes and a fast
      // transfer visibly throbs; no bytes, no throb.
      final double norm = dimmed ? 0 : trafficRateNormForBps(totalBps);
      final double pulse =
          1 + math.sin(phase * math.pi * 2) * (0.05 + 0.22 * norm);
      final Offset center = Offset(size.width / 2, size.height / 2);
      canvas.drawCircle(
        center,
        (9 + 5 * norm) * pulse,
        Paint()..color = _core.withValues(alpha: (0.10 + 0.16 * norm) * alpha),
      );
      canvas.drawCircle(
        center,
        (5 + 2.5 * norm) * pulse,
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
/// upload rises above it; depth is the fixed log scale
/// ([trafficRateNorm]), never the window maximum, so a past
/// peak cannot flatten the current rate into the axis. Fewer
/// than two samples draw a flat lane at the current rate so a
/// just-connected card still shows its streams instead of an
/// empty box.
List<Offset> trafficRiverOffsets(
  List<TrafficPoint> points,
  Size size, {
  required bool download,
  required num currentBps,
}) {
  if (size.isEmpty) return const <Offset>[];
  double rateOf(TrafficPoint p) => TrafficPoint.sanitizeRateMbps(
        download ? p.downloadMbps : p.uploadMbps,
      );
  final double centreY = size.height * 0.52;
  final double depth = size.height * 0.36;
  double yFor(double mbps) {
    final double t = trafficRateNorm(mbps);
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

  /// Smoothed rates (bytes/s) the packet density runs on;
  /// 0 while disconnected.
  final double downloadBps;
  final double uploadBps;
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
      final double alpha = dimmed ? 0.55 : 1;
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
    required double bps,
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

    // Density follows the smoothed rate, capped by lane width
    // so a narrow card never turns into a bead curtain.
    final int widthCap = (size.width / 8.5).floor().clamp(8, 40);
    final int count = math.min(packetCountForRate(bps), widthCap);
    if (count == 0) return;
    final List<ui.PathMetric> metrics = curve.computeMetrics().toList();
    if (metrics.isEmpty) return;
    final ui.PathMetric metric = metrics.first;
    if (metric.length <= 0) return;
    // Hoisted paints, recoloured never (one colour per lane):
    // three Paints per lane per frame instead of three per
    // packet. Colours / radii are unchanged.
    final Paint glowPaint = Paint()
      ..color = color.withValues(alpha: 0.12 * alpha);
    final Paint corePaint = Paint()
      ..color = color.withValues(alpha: 0.95 * alpha);
    final Paint highlightPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.9 * alpha);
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
      final double radius = 1.2 + ((i * 29) % 10) / 10 * 1.4;
      canvas.drawCircle(centre, radius * 2, glowPaint);
      canvas.drawCircle(centre, radius, corePaint);
      canvas.drawCircle(centre, radius * 0.45, highlightPaint);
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
