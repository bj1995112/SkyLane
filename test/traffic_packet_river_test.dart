// 流量卡数据包河流完整版: counting口径 (应用进入 only counts
// identified apps, outbound buckets classify that same subset,
// 拦截/DNS never padded), peak/average summary, packet density,
// motion rules, tap-through to 洞察, and narrow / large-text /
// English rendering without overflow.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/pages/insights_page.dart'
    show DecisionKind, InsightsOpenRequest, InsightsOpenTarget;
import 'package:skylane/ui/widgets/traffic_packet_river.dart';

ActiveConnection _conn({
  required String id,
  required String outbound,
  String outboundType = 'selector',
  String network = 'tcp',
  ConnectionOrigin origin = const ConnectionOrigin(
    packageNames: <String>['com.example.chat'],
  ),
}) {
  return ActiveConnection(
    id: id,
    domain: 'example.com',
    destination: 'example.com:443',
    outbound: outbound,
    outboundType: outboundType,
    rule: '',
    network: network,
    uplinkBytes: 100,
    downlinkBytes: 200,
    since: DateTime(2026, 12, 31),
    origin: origin,
  );
}

void _mockKernelChannels() {
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final String name in <String>[
    'com.skylane.app/kernel',
    'com.skylane.app/kernel_events',
  ]) {
    messenger.setMockMethodCallHandler(
      MethodChannel(name),
      (MethodCall call) async => null,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _mockKernelChannels();
  group('countTrafficFlow口径', () {
    test('应用进入 only counts apps; buckets classify the same subset', () {
      final TrafficFlowCounts flow = countTrafficFlow(<ActiveConnection>[
        _conn(id: 'a1', outbound: 'HK 01'),
        _conn(id: 'a2', outbound: 'JP 02', network: 'udp'),
        _conn(id: 'a3', outbound: 'direct', outboundType: 'direct'),
        _conn(id: 'a4', outbound: '', outboundType: '', network: 'udp'),
        _conn(id: 'a5', outbound: 'block', outboundType: 'block'),
        _conn(id: 'a6', outbound: 'dns', outboundType: 'dns', network: 'udp'),
        // Not apps: internal, LAN device, unidentified.
        _conn(
          id: 'i1',
          outbound: 'HK 01',
          origin: const ConnectionOrigin(
            packageNames: <String>[ConnectionOrigin.ownPackage],
          ),
        ),
        _conn(
          id: 'l1',
          outbound: 'HK 01',
          origin: const ConnectionOrigin(
            inbound: 'lan-in',
            sourceAddress: '192.168.1.20:51000',
            user: 'guest',
          ),
        ),
        _conn(
          id: 'u1',
          outbound: 'direct',
          outboundType: 'direct',
          network: 'udp',
          origin: const ConnectionOrigin(inboundType: 'tun'),
        ),
        _conn(id: 'a7', outbound: 'HK 01', network: ''),
      ]);
      expect(flow.appTotal, 7);
      expect(flow.proxy, 3);
      expect(flow.direct, 1);
      expect(flow.unknown, 1);
      expect(flow.block, 1);
      expect(flow.dns, 1);
      // Left and right always add up.
      expect(
        flow.proxy + flow.direct + flow.unknown + flow.block + flow.dns,
        flow.appTotal,
      );
      // 活跃连接 / TCP / UDP cover every origin.
      expect(flow.activeTotal, 10);
      expect(flow.tcp, 5);
      expect(flow.udp, 4);
      expect(flow.otherNetwork, 1);
      expect(flow.tcp + flow.udp + flow.otherNetwork, flow.activeTotal);
    });

    test('decision classification mirrors insights', () {
      expect(trafficDecisionKindOf('node', 'direct'), DecisionKind.direct);
      expect(trafficDecisionKindOf('direct', ''), DecisionKind.direct);
      expect(trafficDecisionKindOf('', 'reject'), DecisionKind.block);
      expect(trafficDecisionKindOf('block', ''), DecisionKind.block);
      expect(trafficDecisionKindOf('', 'dns'), DecisionKind.dns);
      expect(trafficDecisionKindOf('', ''), DecisionKind.unknown);
      expect(trafficDecisionKindOf('未知出口', ''), DecisionKind.unknown);
      expect(trafficDecisionKindOf('HK 01', 'selector'), DecisionKind.proxy);
      expect(trafficDecisionKindOf('AI池', 'urltest'), DecisionKind.proxy);
    });
  });

  group('rate summary + packet density', () {
    test('peak / average from the sampled window', () {
      final DateTime t = DateTime(2026, 12, 31);
      TrafficPoint p(double down, double up, int i) => TrafficPoint(
            at: t.add(Duration(seconds: i * 2)),
            downloadMbps: down,
            uploadMbps: up,
          );
      final TrafficRateSummary s = summarizeTrafficRates(<TrafficPoint>[
        p(8, 1, 0),
        p(20, 3, 1),
        p(16, 2, 2),
        p(12, 1.5, 3),
      ]);
      expect(s.sampleCount, 4);
      expect(s.peakDownloadMbps, 20);
      expect(s.peakUploadMbps, 3);
      expect(s.averageDownloadMbps, 14);
      expect(s.averageUploadMbps, 1.875);
      final TrafficRateSummary empty =
          summarizeTrafficRates(const <TrafficPoint>[]);
      expect(empty.hasSamples, isFalse);
    });

    test('density and speed grow with rate, zero at zero', () {
      expect(packetCountForRate(0), 0);
      expect(packetRiverSpeed(0), 0);
      final List<int> counts = <int>[
        for (final int bps in <int>[1024, 51200, 512000, 5120000, 51200000])
          packetCountForRate(bps),
      ];
      for (int i = 1; i < counts.length; i++) {
        expect(counts[i], greaterThan(counts[i - 1]));
      }
      expect(packetRiverSpeed(51200000), greaterThan(packetRiverSpeed(51200)));
      expect(packetCountForRate(1 << 30), lessThanOrEqualTo(40));
      // 实时进出 stream: density/speed follow the rate first,
      // live count second. No app + no bytes is an empty
      // stream; no app but real bytes still flows (unknown).
      expect(
        flowParticleCount(appTotal: 0, totalBps: 0, connected: true),
        0,
      );
      expect(
        flowParticleCount(appTotal: 0, totalBps: 1000000, connected: true),
        greaterThan(0),
      );
      expect(
        flowParticleCount(appTotal: 4, totalBps: 1000000, connected: false),
        0,
      );
      expect(
        flowParticleCount(appTotal: 12, totalBps: 1000000, connected: true),
        greaterThan(
          flowParticleCount(appTotal: 2, totalBps: 1000000, connected: true),
        ),
      );
      expect(
        flowParticleSpeed(appTotal: 12, totalBps: 5000000, connected: true),
        greaterThan(
          flowParticleSpeed(appTotal: 2, totalBps: 50000, connected: true),
        ),
      );
      final Set<Color> colors = <Color>{
        for (final DecisionKind k in DecisionKind.values)
          trafficDecisionColor(k),
      };
      expect(colors, hasLength(DecisionKind.values.length));
    });

    test('log mapping档位: 0/10K/100K/1M/10M visible steps', () {
      // (label, bytes/s, norm, river packets, river speed)
      const List<(String, int, double, int, double)> rows =
          <(String, int, double, int, double)>[
        ('0', 0, 0, 0, 0),
        ('10K', 10 * 1024, 0.128, 9, 0.150),
        ('100K', 100 * 1024, 0.376, 18, 0.287),
        ('1M', 1024 * 1024, 0.675, 28, 0.451),
        ('10M', 10 * 1024 * 1024, 0.977, 39, 0.617),
      ];
      for (final (String label, int bps, double norm, int count, double speed)
          in rows) {
        expect(trafficRateNormForBps(bps), closeTo(norm, 0.01), reason: label);
        expect(packetCountForRate(bps), count, reason: label);
        expect(packetRiverSpeed(bps), closeTo(speed, 0.01), reason: label);
      }
      // Every decade step is肉眼可辨, not a rounding wobble.
      for (int i = 2; i < rows.length; i++) {
        expect(rows[i].$3 - rows[i - 1].$3, greaterThan(0.24));
        expect(rows[i].$4 - rows[i - 1].$4, greaterThanOrEqualTo(8));
        expect(rows[i].$5 - rows[i - 1].$5, greaterThan(0.12));
      }
      // Anchor/top of the fixed scale.
      expect(trafficRateNorm(0.05), closeTo(0.091, 0.01));
      expect(trafficRateNorm(100), 1);
      expect(trafficRateNorm(10000), 1);
      expect(trafficRateNorm(double.nan), 0);
    });

    test('flow density: rate dominates, appTotal 20 not saturated', () {
      const List<int> rates = <int>[
        10 * 1024,
        100 * 1024,
        1024 * 1024,
        10 * 1024 * 1024,
      ];
      final List<int> withApps = <int>[
        for (final int bps in rates)
          flowParticleCount(appTotal: 20, totalBps: bps, connected: true),
      ];
      expect(withApps, <int>[20, 27, 36, 45]);
      for (int i = 1; i < withApps.length; i++) {
        expect(withApps[i] - withApps[i - 1], greaterThanOrEqualTo(7));
      }
      // No identified app: density still follows the bytes.
      final List<int> unknownOnly = <int>[
        for (final int bps in rates)
          flowParticleCount(appTotal: 0, totalBps: bps, connected: true),
      ];
      expect(unknownOnly, <int>[10, 17, 26, 35]);
      // Connection lift is capped at about 0.08 of speed.
      final double lift = flowParticleSpeed(
            appTotal: 100,
            totalBps: 1024 * 1024,
            connected: true,
          ) -
          packetRiverSpeed(1024 * 1024);
      expect(lift, closeTo(0.08, 0.001));
      expect(
        flowParticleSpeed(appTotal: 0, totalBps: 1024 * 1024, connected: true),
        packetRiverSpeed(1024 * 1024),
      );
      expect(
        flowParticleSpeed(appTotal: 0, totalBps: 0, connected: true),
        0,
      );
      // Per-lane cap by width: the 92px card lane holds ≤ 14.
      expect(flowLaneParticleCap(92), lessThanOrEqualTo(14));
      expect(flowLaneParticleCap(58), lessThan(flowLaneParticleCap(92)));
      expect(flowLaneParticleCap(0), 0);
    });

    test('flow particle colours follow real outbound proportions', () {
      TrafficFlowCounts counts({
        int proxy = 0,
        int direct = 0,
        int unknown = 0,
        int block = 0,
        int dns = 0,
      }) =>
          TrafficFlowCounts(
            appTotal: proxy + direct + unknown + block + dns,
            proxy: proxy,
            direct: direct,
            unknown: unknown,
            block: block,
            dns: dns,
            activeTotal: proxy + direct + unknown + block + dns,
            tcp: 0,
            udp: 0,
            otherNetwork: 0,
          );
      Map<DecisionKind, int> tally(List<DecisionKind> kinds) =>
          <DecisionKind, int>{
            for (final DecisionKind k in DecisionKind.values)
              k: kinds.where((DecisionKind e) => e == k).length,
          };
      // 6/2/1/1/0 over 20 particles allocates exactly, and
      // kinds interleave instead of clustering by colour.
      final List<DecisionKind> mixed = flowParticleKinds(
        counts(proxy: 6, direct: 2, unknown: 1, block: 1),
        20,
      );
      expect(tally(mixed), <DecisionKind, int>{
        DecisionKind.proxy: 12,
        DecisionKind.direct: 4,
        DecisionKind.unknown: 2,
        DecisionKind.block: 2,
        DecisionKind.dns: 0,
      });
      expect(mixed.take(6).toSet().length, greaterThan(2));
      // Every bucket present gets its share at lane scale.
      final Map<DecisionKind, int> lane = tally(flowParticleKinds(
        counts(proxy: 3, direct: 1, unknown: 1, block: 1, dns: 1),
        14,
      ));
      expect(lane[DecisionKind.proxy], 6);
      for (final DecisionKind k in <DecisionKind>[
        DecisionKind.direct,
        DecisionKind.unknown,
        DecisionKind.block,
        DecisionKind.dns,
      ]) {
        expect(lane[k], 2, reason: '$k');
      }
      // Bytes with no identified app: all unknown grey, never
      // guessed into proxy/direct.
      expect(
        flowParticleKinds(counts(), 9),
        everyElement(DecisionKind.unknown),
      );
      expect(flowParticleKinds(counts(proxy: 1), 0), isEmpty);
    });

    test('curve depth uses fixed log scale, peak cannot flatten it', () {
      final DateTime t = DateTime(2026, 12, 31);
      TrafficPoint p(double down, int i) => TrafficPoint(
            at: t.add(Duration(seconds: i)),
            downloadMbps: down,
            uploadMbps: 0,
          );
      const Size size = Size(320, 118);
      // 100 KB/s ≈ 0.82 Mbps sits at the same depth whether or
      // not a 100 Mbps peak shares the window.
      final List<Offset> calm = trafficRiverOffsets(
        <TrafficPoint>[p(0.8192, 0), p(0.8192, 1)],
        size,
        download: true,
        currentBps: 100 * 1024,
      );
      final List<Offset> spiky = trafficRiverOffsets(
        <TrafficPoint>[p(0.8192, 0), p(100, 1), p(0.8192, 2)],
        size,
        download: true,
        currentBps: 100 * 1024,
      );
      expect(spiky.first.dy, calm.first.dy);
      expect(spiky.last.dy, calm.first.dy);
      expect(spiky[1].dy, greaterThan(calm.first.dy));
      // Depth steps across the档位 are clearly separated.
      double depthOf(double mbps) => trafficRiverOffsets(
            <TrafficPoint>[p(mbps, 0), p(mbps, 1)],
            size,
            download: true,
            currentBps: 0,
          ).first.dy;
      final List<double> depths = <double>[
        depthOf(0),
        depthOf(0.08192), // 10 KB/s
        depthOf(0.8192), // 100 KB/s
        depthOf(8.38861), // 1 MB/s
        depthOf(83.88608), // 10 MB/s
      ];
      for (int i = 1; i < depths.length; i++) {
        expect(depths[i] - depths[i - 1], greaterThan(4),
            reason: 'depth step $i');
      }
    });

    test('river lanes stay in the box, download below upload', () {
      final DateTime t = DateTime(2026, 12, 31);
      final List<TrafficPoint> points = <TrafficPoint>[
        for (int i = 0; i < 6; i++)
          TrafficPoint(
            at: t.add(Duration(seconds: i)),
            downloadMbps: i.isEven ? 30 : -900,
            uploadMbps: i.isEven ? 4 : double.nan,
          ),
      ];
      const Size size = Size(320, 118);
      final List<Offset> down = trafficRiverOffsets(
        points,
        size,
        download: true,
        currentBps: 1000000,
      );
      final List<Offset> up = trafficRiverOffsets(
        points,
        size,
        download: false,
        currentBps: 100000,
      );
      for (final Offset o in <Offset>[...down, ...up]) {
        expect(o.dx, inInclusiveRange(0, size.width));
        expect(o.dy, inInclusiveRange(0, size.height));
      }
      expect(down.first.dy, greaterThan(size.height / 2));
      expect(up.first.dy, lessThan(size.height / 2));
      // No history yet: flat lane, still drawable.
      expect(
        trafficRiverOffsets(const <TrafficPoint>[], size,
            download: true, currentBps: 0),
        hasLength(2),
      );
    });
  });

  group('river motion rules', () {
    Future<TrafficPacketRiverPainter> pumpRiver(
      WidgetTester tester, {
      required bool connected,
      required String homeAnimation,
      bool disableAnimations = false,
      int downloadBps = 2000000,
      int uploadBps = 300000,
    }) async {
      final DateTime t = DateTime(2026, 12, 31);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: Scaffold(
              body: SizedBox(
                height: 118,
                child: TrafficPacketRiver(
                  points: <TrafficPoint>[
                    for (int i = 0; i < 8; i++)
                      TrafficPoint(
                        at: t.add(Duration(seconds: i * 2)),
                        downloadMbps: 10 + i.toDouble(),
                        uploadMbps: 2,
                      ),
                  ],
                  downloadBps: connected ? downloadBps : 0,
                  uploadBps: connected ? uploadBps : 0,
                  connected: connected,
                  homeAnimation: homeAnimation,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final CustomPaint paint =
          tester.widget<CustomPaint>(find.byType(CustomPaint).last);
      return paint.painter! as TrafficPacketRiverPainter;
    }

    Future<double> phaseAfter(
      WidgetTester tester,
      Duration step,
    ) async {
      await tester.pump(step);
      await tester.pump(const Duration(milliseconds: 16));
      final CustomPaint paint =
          tester.widget<CustomPaint>(find.byType(CustomPaint).last);
      return (paint.painter! as TrafficPacketRiverPainter).downloadPhase;
    }

    testWidgets('always + connected flows', (WidgetTester tester) async {
      final TrafficPacketRiverPainter first = await pumpRiver(
        tester,
        connected: true,
        homeAnimation: 'always',
      );
      final double later =
          await phaseAfter(tester, const Duration(milliseconds: 300));
      expect(later, isNot(first.downloadPhase));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('reduced motion and disconnected stay still',
        (WidgetTester tester) async {
      TrafficPacketRiverPainter first = await pumpRiver(
        tester,
        connected: true,
        homeAnimation: 'always',
        disableAnimations: true,
      );
      expect(
        await phaseAfter(tester, const Duration(seconds: 1)),
        first.downloadPhase,
      );
      first = await pumpRiver(
        tester,
        connected: false,
        homeAnimation: 'always',
      );
      expect(first.dimmed, isTrue);
      expect(
        await phaseAfter(tester, const Duration(seconds: 1)),
        first.downloadPhase,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('stopAfter rests after the window',
        (WidgetTester tester) async {
      await pumpRiver(
        tester,
        connected: true,
        homeAnimation: 'stopAfter',
      );
      await tester.pump(const Duration(seconds: 9));
      final double rested =
          await phaseAfter(tester, const Duration(milliseconds: 16));
      expect(
        await phaseAfter(tester, const Duration(seconds: 1)),
        rested,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    /// Advance fake time in frame-sized steps so the ticker
    /// integrates smoothing the way real frames would.
    Future<void> advance(WidgetTester tester, Duration total) async {
      int remainingMs = total.inMilliseconds;
      while (remainingMs > 0) {
        final int step = remainingMs >= 100 ? 100 : remainingMs;
        await tester.pump(Duration(milliseconds: step));
        remainingMs -= step;
      }
    }

    TrafficPacketRiverPainter riverPainter(WidgetTester tester) {
      final CustomPaint paint =
          tester.widget<CustomPaint>(find.byType(CustomPaint).last);
      return paint.painter! as TrafficPacketRiverPainter;
    }

    testWidgets('fake time: phase speed档差 100K vs 10M',
        (WidgetTester tester) async {
      Future<double> phaseDelta(int bps) async {
        final TrafficPacketRiverPainter first = await pumpRiver(
          tester,
          connected: true,
          homeAnimation: 'always',
          downloadBps: bps,
          uploadBps: 0,
        );
        await advance(tester, const Duration(milliseconds: 500));
        final double delta =
            (riverPainter(tester).downloadPhase - first.downloadPhase) % 1;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        return delta;
      }

      final double slow = await phaseDelta(100 * 1024);
      final double fast = await phaseDelta(10 * 1024 * 1024);
      // ≈ 0.29 vs 0.62 lengths/s over half a second.
      expect(slow, closeTo(0.14, 0.04));
      expect(fast, closeTo(0.31, 0.04));
      expect(fast - slow, greaterThan(0.1));
    });

    testWidgets('instant 0 sample decays, does not stop dead',
        (WidgetTester tester) async {
      await pumpRiver(
        tester,
        connected: true,
        homeAnimation: 'always',
        downloadBps: 2000000,
        uploadBps: 0,
      );
      await advance(tester, const Duration(milliseconds: 300));
      // One instantaneous 0 sample: stream keeps flowing while
      // the smoothed rate decays.
      await pumpRiver(
        tester,
        connected: true,
        homeAnimation: 'always',
        downloadBps: 0,
        uploadBps: 0,
      );
      final double phaseAtZero = riverPainter(tester).downloadPhase;
      await advance(tester, const Duration(milliseconds: 500));
      final TrafficPacketRiverPainter decaying = riverPainter(tester);
      expect(decaying.downloadPhase, isNot(phaseAtZero));
      expect(decaying.downloadBps, greaterThan(0));
      expect(decaying.downloadBps, lessThan(2000000));
      // Given a few seconds of true zero it settles to rest.
      await advance(tester, const Duration(seconds: 6));
      final double restedPhase = riverPainter(tester).downloadPhase;
      expect(riverPainter(tester).downloadBps, 0);
      await advance(tester, const Duration(seconds: 1));
      expect(riverPainter(tester).downloadPhase, restedPhase);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('stopAfter wakes on marked rate change only',
        (WidgetTester tester) async {
      await pumpRiver(
        tester,
        connected: true,
        homeAnimation: 'stopAfter',
        downloadBps: 100 * 1024,
        uploadBps: 0,
      );
      await advance(tester, const Duration(seconds: 9));
      final double restedPhase = riverPainter(tester).downloadPhase;
      await advance(tester, const Duration(seconds: 1));
      expect(riverPainter(tester).downloadPhase, restedPhase);
      // Small jitter (100K → 130K) must not wake it.
      await pumpRiver(
        tester,
        connected: true,
        homeAnimation: 'stopAfter',
        downloadBps: 130 * 1024,
        uploadBps: 0,
      );
      await advance(tester, const Duration(seconds: 1));
      expect(riverPainter(tester).downloadPhase, restedPhase);
      // A marked change (→ 10M) wakes it for another window,
      // then it rests again.
      await pumpRiver(
        tester,
        connected: true,
        homeAnimation: 'stopAfter',
        downloadBps: 10 * 1024 * 1024,
        uploadBps: 0,
      );
      await advance(tester, const Duration(milliseconds: 500));
      expect(riverPainter(tester).downloadPhase, isNot(restedPhase));
      await advance(tester, const Duration(seconds: 9));
      final double restedAgain = riverPainter(tester).downloadPhase;
      await advance(tester, const Duration(seconds: 1));
      expect(riverPainter(tester).downloadPhase, restedAgain);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('flow: unknown bytes flow, freeze rules hold',
        (WidgetTester tester) async {
      const TrafficFlowCounts noApps = TrafficFlowCounts(
        appTotal: 0,
        proxy: 0,
        direct: 0,
        unknown: 0,
        block: 0,
        dns: 0,
        activeTotal: 3,
        tcp: 3,
        udp: 0,
        otherNetwork: 0,
      );
      Future<TrafficFlowParticlesPainter> pumpFlow({
        required bool connected,
        bool disableAnimations = false,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: Scaffold(
                body: SizedBox(
                  width: 92,
                  height: 54,
                  child: TrafficFlowParticles(
                    flow: noApps,
                    totalBps: connected ? 1024 * 1024 : 0,
                    connected: connected,
                    homeAnimation: 'always',
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final CustomPaint paint =
            tester.widget<CustomPaint>(find.byType(CustomPaint).last);
        return paint.painter! as TrafficFlowParticlesPainter;
      }

      TrafficFlowParticlesPainter flowPainter() {
        final CustomPaint paint =
            tester.widget<CustomPaint>(find.byType(CustomPaint).last);
        return paint.painter! as TrafficFlowParticlesPainter;
      }

      // appTotal 0 but real bytes: unknown-grey stream flows.
      final TrafficFlowParticlesPainter first = await pumpFlow(connected: true);
      expect(first.totalBps, greaterThan(0));
      await advance(tester, const Duration(milliseconds: 500));
      expect(flowPainter().phase, isNot(first.phase));
      // Reduced motion freezes it.
      final TrafficFlowParticlesPainter reduced =
          await pumpFlow(connected: true, disableAnimations: true);
      await advance(tester, const Duration(seconds: 1));
      expect(flowPainter().phase, reduced.phase);
      // Disconnected freezes and dims it.
      final TrafficFlowParticlesPainter off = await pumpFlow(connected: false);
      expect(off.dimmed, isTrue);
      expect(off.totalBps, 0);
      await advance(tester, const Duration(seconds: 1));
      expect(flowPainter().phase, off.phase);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('dashboard traffic card', () {
    late AppController controller;
    late EngineController engine;
    late DateTime now;
    late List<InsightsOpenRequest> opened;
    bool disposed = false;

    KernelConnectionEvent connEvent(
      String id, {
      required String outbound,
      String outboundType = 'selector',
      String network = 'tcp',
      List<String> packages = const <String>['com.example.chat'],
      String inbound = 'tun-in',
      String inboundType = 'tun',
      String user = '',
    }) {
      return KernelConnectionEvent(
        type: 0,
        id: id,
        uplinkDelta: 1000,
        downlinkDelta: 2000,
        outbound: outbound,
        outboundType: outboundType,
        rule: '',
        domain: 'example.com',
        destination: 'example.com:443',
        network: network,
        source: '10.0.0.2:51000',
        inbound: inbound,
        inboundType: inboundType,
        user: user,
        processInfo: KernelProcessInfo(packageNames: packages),
      );
    }

    void feedTraffic(double downMbps, double upMbps,
        {int sessionDown = 48 * 1024 * 1024, int sessionUp = 6 * 1024 * 1024}) {
      engine.debugIngestKernelEvent(
        KernelTrafficEvent(
          TrafficStats(
            uplinkBytes: sessionUp,
            downlinkBytes: sessionDown,
            uplinkBps: (upMbps * 1000000 / 8).round(),
            downlinkBps: (downMbps * 1000000 / 8).round(),
            connectionsIn: 7,
            connectionsOut: 7,
          ),
        ),
      );
      now = now.add(const Duration(seconds: 3));
    }

    void feedConnectedData() {
      engine.debugIngestKernelEvent(
        const KernelStateEvent(KernelState.running, null),
      );
      feedTraffic(8, 1);
      feedTraffic(20, 3);
      feedTraffic(16, 2);
      feedTraffic(12, 1.5);
      engine.debugIngestKernelEvent(
        KernelConnectionsEvent(<KernelConnectionEvent>[
          connEvent('a1', outbound: 'HK 01'),
          connEvent('a2', outbound: 'JP 02', network: 'udp'),
          connEvent('a3', outbound: 'direct', outboundType: 'direct'),
          connEvent('a4', outbound: '', outboundType: '', network: 'udp'),
          connEvent(
            'i1',
            outbound: 'HK 01',
            packages: const <String>[ConnectionOrigin.ownPackage],
          ),
          connEvent(
            'l1',
            outbound: 'HK 01',
            packages: const <String>[],
            inbound: 'lan-in',
            inboundType: 'socks',
            user: 'guest',
          ),
          connEvent(
            'u1',
            outbound: 'direct',
            outboundType: 'direct',
            network: 'udp',
            packages: const <String>[],
          ),
        ]),
      );
    }

    Future<void> pumpCard(
      WidgetTester tester, {
      String language = 'zh-Hans',
      Size physicalSize = const Size(780, 2600),
      double textScale = 1,
      bool disableAnimations = false,
      bool withCallback = true,
    }) async {
      tester.view.physicalSize = physicalSize;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      controller.settings.language = language;
      await tester.pumpWidget(
        SkyL10n(
          language: language,
          child: MaterialApp(
            theme: AppTheme.light(),
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(textScale),
                disableAnimations: disableAnimations,
              ),
              child: child!,
            ),
            home: Scaffold(
              body: DashboardPage(
                engine: engine,
                controller: controller,
                exits: const <ExitNode>[],
                selectedExit: null,
                onToggleConnection: () async {},
                onExitSelected: (_) {},
                onOpenInsights: withCallback ? opened.add : null,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
    }

    setUp(() {
      now = DateTime(2026, 12, 31, 12);
      opened = <InsightsOpenRequest>[];
      disposed = false;
      controller = AppController();
      controller.setHomeCards(<String>[HomeCards.trafficSession]);
      controller.setHomeTrafficCollapsed(false); // 本组看展开卡，显式展开（默认收起）
      engine = EngineController(
        app: controller,
        store: MemoryEngineStateStore(),
        clock: () => now,
      );
    });

    tearDown(() {
      if (!disposed) {
        engine.dispose();
        controller.dispose();
      }
    });

    /// Unmount + dispose inside the test so engine health-probe
    /// timers are cancelled before invariant verification.
    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      engine.dispose();
      controller.dispose();
      disposed = true;
    }

    testWidgets('complete card: rates, stats, live in/out, tap targets',
        (WidgetTester tester) async {
      feedConnectedData();
      await pumpCard(tester);

      // River + current rates.
      expect(find.byKey(const ValueKey<String>('traffic-packet-river-panel')),
          findsOneWidget);
      expect(find.text('↓下载'), findsOneWidget);
      expect(find.text('↑上传'), findsOneWidget);
      expect(find.text('1.43 MB/s'), findsOneWidget);
      // Peak / average / session / duration / today / active.
      expect(find.textContaining('峰值 '), findsOneWidget);
      expect(find.textContaining('2.38 MB/s'), findsOneWidget);
      expect(find.textContaining('平均 '), findsOneWidget);
      expect(find.textContaining('1.67 MB/s'), findsOneWidget);
      expect(find.text('本次流量'), findsOneWidget);
      expect(find.text('连接时长'), findsOneWidget);
      expect(find.text('今日流量'), findsOneWidget);
      expect(find.text('活跃连接'), findsOneWidget);
      expect(find.text('TCP 4 · UDP 3'), findsOneWidget);
      // 实时进出 replaced the 7-day bars; no padded 拦截/DNS rows.
      expect(find.text('实时进出'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('traffic-live-flow-card')),
          findsOneWidget);
      expect(find.byType(TrafficFlowParticles), findsOneWidget);
      expect(find.textContaining('近 7 天'), findsNothing);
      expect(find.text('应用进入'), findsOneWidget);
      expect(find.text('代理出去'), findsOneWidget);
      expect(find.text('直连'), findsOneWidget);
      expect(find.text('未知'), findsOneWidget);
      expect(find.text('含未上报'), findsOneWidget);
      expect(find.text('拦截'), findsNothing);
      expect(find.text('DNS'), findsNothing);
      // Counts: app 4 = proxy 2 + direct 1 + unknown 1.
      expect(find.text('4'), findsWidgets);
      expect(find.text('2'), findsWidgets);
      expect(find.text('1'), findsWidgets);

      // Every number is a real tap target of usable size.
      for (final String key in <String>[
        'traffic-flow-apps',
        'traffic-flow-proxy',
        'traffic-flow-direct',
        'traffic-flow-unknown',
      ]) {
        final Finder finder = find.byKey(ValueKey<String>(key));
        expect(finder, findsOneWidget, reason: key);
        expect(tester.getSize(finder).height, greaterThanOrEqualTo(48),
            reason: key);
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(finder);
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(opened, <InsightsOpenRequest>[
        (target: InsightsOpenTarget.apps, decision: null),
        (target: InsightsOpenTarget.connections, decision: DecisionKind.proxy),
        (target: InsightsOpenTarget.connections, decision: DecisionKind.direct),
        (
          target: InsightsOpenTarget.connections,
          decision: DecisionKind.unknown
        ),
      ]);

      // Signature: real 拦截 + DNS app connections fold into
      // the one-row 未知 count with a small breakdown — no
      // separate 拦截 / DNS rows breaking the approved layout.
      engine.debugIngestKernelEvent(
        KernelConnectionsEvent(<KernelConnectionEvent>[
          connEvent('a5', outbound: 'block', outboundType: 'block'),
          connEvent('a6', outbound: 'dns', outboundType: 'dns', network: 'udp'),
        ]),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('拦截'), findsNothing);
      expect(find.text('DNS'), findsNothing);
      expect(find.text('含拦截1·DNS1'), findsOneWidget);
      expect(find.text('TCP 5 · UDP 4'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('traffic-flow-unknown')),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(
        find.byKey(const ValueKey<String>('traffic-flow-unknown')),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(opened.last, (
        target: InsightsOpenTarget.connections,
        decision: DecisionKind.unknown,
      ));

      // Signature: a new peak sample re-renders the peak tile.
      feedTraffic(40, 2);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.textContaining('峰值 4.77 MB/s'), findsOneWidget);

      await finish(tester);
    });

    testWidgets('stat tiles: active taps insights, session/today open drawer',
        (WidgetTester tester) async {
      feedConnectedData();
      await pumpCard(tester, disableAnimations: true);

      final Finder active =
          find.byKey(const ValueKey<String>('traffic-stat-active'));
      await tester.ensureVisible(active);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(active);
      await tester.pump(const Duration(milliseconds: 100));
      expect(opened, <InsightsOpenRequest>[
        (target: InsightsOpenTarget.connections, decision: null),
      ]);

      // 本次流量 opens the detail sheet at the session range.
      final Finder session =
          find.byKey(const ValueKey<String>('traffic-stat-session'));
      await tester.ensureVisible(session);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(session);
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('流量详细'), findsOneWidget);
      expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey<String>('traffic-detail-total')))
            .data,
        '54.0 MB',
      );
      // Range switch re-reads the real daily buckets.
      await tester
          .tap(find.byKey(const ValueKey<String>('traffic-detail-range-7')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.textContaining('日均'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('流量详细'), findsNothing);

      // 今日流量 opens the same sheet at the today range.
      final Finder today =
          find.byKey(const ValueKey<String>('traffic-stat-today'));
      await tester.ensureVisible(today);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(today);
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('流量详细'), findsOneWidget);
      expect(find.textContaining('累计流量'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      await finish(tester);
    });

    testWidgets('disconnected: still river, zeroed flow, no fake rows',
        (WidgetTester tester) async {
      await pumpCard(tester);
      expect(find.textContaining('未连接 · 河流静止'), findsOneWidget);
      expect(find.text('应用进入'), findsOneWidget);
      expect(find.text('直连'), findsOneWidget);
      expect(find.text('未知'), findsOneWidget);
      expect(find.text('拦截'), findsNothing);
      expect(find.text('DNS'), findsNothing);
      final TrafficPacketRiver river =
          tester.widget<TrafficPacketRiver>(find.byType(TrafficPacketRiver));
      expect(river.connected, isFalse);
      expect(river.downloadBps, 0);
      await finish(tester);
    });

    testWidgets('English, narrow, large text: no overflow',
        (WidgetTester tester) async {
      feedConnectedData();
      await pumpCard(
        tester,
        language: 'en',
        physicalSize: const Size(640, 2200),
        textScale: 2,
        disableAnimations: true,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Live in / out'), findsOneWidget);
      expect(find.text('Apps in'), findsOneWidget);
      expect(find.text('Proxy out'), findsOneWidget);
      expect(find.text('Direct'), findsOneWidget);
      expect(find.text('Unknown'), findsOneWidget);
      expect(find.text('incl. unreported'), findsOneWidget);
      expect(find.textContaining('Peak '), findsOneWidget);
      expect(find.textContaining('Average '), findsOneWidget);
      expect(find.text('Session traffic'), findsOneWidget);
      expect(find.text('Active connections'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('Chinese narrow large text: no overflow',
        (WidgetTester tester) async {
      feedConnectedData();
      await pumpCard(
        tester,
        physicalSize: const Size(640, 2200),
        textScale: 1.6,
        disableAnimations: true,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('实时进出'), findsOneWidget);
      await finish(tester);
    });
  });
}
