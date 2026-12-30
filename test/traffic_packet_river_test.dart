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
      expect(packetCountForRate(1 << 30), lessThanOrEqualTo(46));
      // 实时进出 stream: density/speed follow live count + rate.
      expect(
        flowParticleCount(appTotal: 0, totalBps: 1000000, connected: true),
        0,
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
                  downloadBps: connected ? 2000000 : 0,
                  uploadBps: connected ? 300000 : 0,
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
