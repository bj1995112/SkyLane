// 首页「流量与会话」卡折叠：默认收起，用户展开后记住，右上角
// 样式菜单归类四种折叠样式（四格小卡 / 速率主视觉 /
// 深色迷你河流 / 双圆环），切换即预览并经 StoredState 持久
// 记住。菜单为首页每卡统一组件（折叠样式/展开样式/主题），
// 折叠数据与展开同源真实值，入口保留。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/pages/insights_page.dart'
    show InsightsOpenRequest, InsightsOpenTarget;
import 'package:skylane/ui/widgets/traffic_packet_river.dart';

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

  test('collapsed + style persist via StoredState, defaults collapsed', () {
    expect(StoredState().homeTrafficCollapsed, isTrue);
    expect(StoredState().homeTrafficCollapsedStyle,
        HomeTrafficCollapsedStyle.fiveTiles);
    expect(
        StoredState.fromJson(<String, dynamic>{}).homeTrafficCollapsed, isTrue);
    // Explicit expanded survives restart.
    expect(
        StoredState.fromJson(StoredState(homeTrafficCollapsed: false).toJson())
            .homeTrafficCollapsed,
        isFalse);
    for (final HomeTrafficCollapsedStyle style
        in HomeTrafficCollapsedStyle.values) {
      final StoredState state = StoredState(
        homeTrafficCollapsed: true,
        homeTrafficCollapsedStyle: style,
      );
      final StoredState back = StoredState.fromJson(state.toJson());
      expect(back.homeTrafficCollapsed, isTrue, reason: style.name);
      expect(back.homeTrafficCollapsedStyle, style, reason: style.name);
    }
    // Garbage reads back as default collapsed + four tiles.
    final StoredState garbage = StoredState.fromJson(<String, dynamic>{
      'homeTrafficCollapsed': 'yes',
      'homeTrafficCollapsedStyle': 'nope',
    });
    expect(garbage.homeTrafficCollapsed, isTrue);
    expect(
        garbage.homeTrafficCollapsedStyle, HomeTrafficCollapsedStyle.fiveTiles);
  });

  group('dashboard traffic card collapse', () {
    late AppController controller;
    late EngineController engine;
    late DateTime now;
    late List<InsightsOpenRequest> opened;
    bool disposed = false;

    KernelConnectionEvent connEvent(String id,
        {String network = 'tcp', String outbound = 'HK 01'}) {
      return KernelConnectionEvent(
        type: 0,
        id: id,
        uplinkDelta: 1000,
        downlinkDelta: 2000,
        outbound: outbound,
        outboundType: 'selector',
        rule: '',
        domain: 'example.com',
        destination: 'example.com:443',
        network: network,
        source: '10.0.0.2:51000',
        inbound: 'tun-in',
        inboundType: 'tun',
        user: '',
        processInfo:
            const KernelProcessInfo(packageNames: <String>['com.example.chat']),
      );
    }

    void feedConnectedData() {
      engine.debugIngestKernelEvent(
        const KernelStateEvent(KernelState.running, null),
      );
      for (final (double, double) sample in <(double, double)>[
        (8, 1),
        (20, 3),
        (16, 2),
        (12, 1.5),
      ]) {
        engine.debugIngestKernelEvent(
          KernelTrafficEvent(
            TrafficStats(
              uplinkBytes: 6 * 1024 * 1024,
              downlinkBytes: 48 * 1024 * 1024,
              uplinkBps: (sample.$2 * 1000000 / 8).round(),
              downlinkBps: (sample.$1 * 1000000 / 8).round(),
              connectionsIn: 7,
              connectionsOut: 7,
            ),
          ),
        );
        now = now.add(const Duration(seconds: 3));
      }
      engine.debugIngestKernelEvent(
        KernelConnectionsEvent(<KernelConnectionEvent>[
          connEvent('a1'),
          connEvent('a2', network: 'udp'),
          connEvent('a3'),
          connEvent('a4', network: 'udp'),
          connEvent('a5'),
          connEvent('a6'),
          connEvent('a7', network: 'udp'),
        ]),
      );
    }

    Future<void> pumpCard(
      WidgetTester tester, {
      String language = 'zh-Hans',
      Size physicalSize = const Size(780, 3200),
      double textScale = 1,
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
                disableAnimations: true,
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
                onOpenInsights: opened.add,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      engine.dispose();
      controller.dispose();
      disposed = true;
    }

    Future<void> pickStyle(WidgetTester tester, String label) async {
      await tester.tap(
          find.byKey(const ValueKey<String>('home-trafficSession-style-menu')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('折叠样式'), findsOneWidget);
      for (final String option in <String>[
        '四格小卡',
        '速率主视觉',
        '深色迷你河流',
        '双圆环',
      ]) {
        expect(find.text(option), findsOneWidget, reason: option);
      }
      final Finder item = find.ancestor(
        of: find.text(label),
        matching: find.byType(CheckedPopupMenuItem<String>),
      );
      await tester.ensureVisible(item);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(item);
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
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

    testWidgets('默认收起四格，展开全貌并记住，菜单切换四样式', (WidgetTester tester) async {
      feedConnectedData();
      await pumpCard(tester);
      expect(tester.takeException(), isNull);

      // 默认收起四格；展开后全貌原样。
      expect(controller.homeTrafficCollapsed, isTrue);
      expect(find.byKey(const ValueKey<String>('traffic-collapsed-four-tiles')),
          findsOneWidget);
      await tester.tap(
          find.byKey(const ValueKey<String>('home-traffic-collapse-toggle')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.homeTrafficCollapsed, isFalse);
      expect(controller.homeTrafficCollapsedStyle,
          HomeTrafficCollapsedStyle.fiveTiles);
      expect(find.text('流量与会话'), findsOneWidget);
      expect(find.bySemanticsLabel('收起'), findsOneWidget);
      expect(find.text('收起'), findsNothing);
      // 样式按钮是调色板图标锚点（语义标签「调色板」），
      // 无「调色板/样式」文字、无样式胶囊。
      expect(find.text('样式'), findsNothing);
      expect(find.text('调色板'), findsNothing);
      expect(
          find.descendant(
              of: find.byKey(
                  const ValueKey<String>('home-trafficSession-style-menu')),
              matching: find.byIcon(Icons.palette_outlined)),
          findsOneWidget);
      expect(
          find.descendant(
              of: find.byKey(
                  const ValueKey<String>('home-trafficSession-style-menu')),
              matching: find.bySemanticsLabel('调色板')),
          findsOneWidget);
      expect(find.byKey(const ValueKey<String>('traffic-packet-river-panel')),
          findsOneWidget);
      expect(find.byKey(const ValueKey<String>('traffic-live-flow-card')),
          findsOneWidget);
      expect(find.byKey(const ValueKey<String>('traffic-stat-session')),
          findsOneWidget);
      // 明细全量在展开：本次 ↓↑ 与活跃 TCP/UDP 真渲染。
      expect(find.text('↓ 48.0 MB · ↑ 6.0 MB'), findsOneWidget);
      expect(find.text('TCP 4 · UDP 3'), findsOneWidget);

      // 标题旁开关收起：默认四格小卡，真实数据，全貌收起。
      await tester.tap(
          find.byKey(const ValueKey<String>('home-traffic-collapse-toggle')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
      expect(controller.homeTrafficCollapsed, isTrue);
      expect(find.bySemanticsLabel('展开'), findsOneWidget);
      expect(find.text('展开'), findsNothing);
      expect(find.byKey(const ValueKey<String>('traffic-collapsed-four-tiles')),
          findsOneWidget);
      expect(find.byKey(const ValueKey<String>('traffic-packet-river-panel')),
          findsNothing);
      expect(find.byKey(const ValueKey<String>('traffic-live-flow-card')),
          findsNothing);
      // Four facts only: 速率（↓↑合并一格）/ 本次 / 今日 /
      // 活跃；TCP/UDP 与 ↓↑明细不在折叠格内。
      expect(find.text('速率'), findsOneWidget);
      expect(find.text('↓ 1.43 MB/s'), findsOneWidget);
      expect(find.text('↑ 0.18 MB/s'), findsOneWidget);
      expect(find.text('54.0 MB'), findsOneWidget);
      expect(find.text('TCP 4 · UDP 3'), findsNothing);

      // 右上角菜单切速率主视觉：即折叠预览并记住。
      await pickStyle(tester, '速率主视觉');
      expect(controller.homeTrafficCollapsedStyle,
          HomeTrafficCollapsedStyle.rateHero);
      expect(controller.homeTrafficCollapsed, isTrue);
      expect(find.byKey(const ValueKey<String>('traffic-collapsed-rate-hero')),
          findsOneWidget);
      expect(find.textContaining('峰值 ↓ 2.38 MB/s'), findsOneWidget);
      expect(find.text('本次'), findsOneWidget);
      expect(find.text('今日'), findsOneWidget);
      expect(find.text('连接时长'), findsOneWidget);

      // 深色迷你河流：同一真实河流紧凑形，活跃入口保留。
      await pickStyle(tester, '深色迷你河流');
      expect(controller.homeTrafficCollapsedStyle,
          HomeTrafficCollapsedStyle.miniRiver);
      expect(find.byKey(const ValueKey<String>('traffic-collapsed-mini-river')),
          findsOneWidget);
      expect(find.byType(TrafficPacketRiver), findsOneWidget);
      await tester.tap(find.text('活跃连接'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(opened, <InsightsOpenRequest>[
        (target: InsightsOpenTarget.connections, decision: null),
      ]);

      // 双圆环：占比为本次会话真实份额 48/54 与 6/54。
      await pickStyle(tester, '双圆环');
      expect(controller.homeTrafficCollapsedStyle,
          HomeTrafficCollapsedStyle.dualRings);
      expect(find.byKey(const ValueKey<String>('traffic-collapsed-dual-rings')),
          findsOneWidget);
      expect(find.text('89%'), findsOneWidget);
      expect(find.text('11%'), findsOneWidget);
      expect(find.text('本次 48.0 MB'), findsOneWidget);
      expect(find.text('本次 6.0 MB'), findsOneWidget);
      // 双环+胶囊整宽铺满：不再挤在左摘要列、右边留空。
      // Both span (nearly) the whole card width, and the
      // chips divide that width equally (2x2 on a phone).
      final Rect cardRect = tester
          .getRect(find.byKey(const ValueKey<String>('home-traffic-card')));
      final Rect ringsRect = tester.getRect(
          find.byKey(const ValueKey<String>('traffic-collapsed-dual-rings')));
      final Rect chipsRect = tester.getRect(
          find.byKey(const ValueKey<String>('traffic-collapsed-chips')));
      expect(ringsRect.width, greaterThan(cardRect.width - 80));
      expect(chipsRect.width, closeTo(ringsRect.width, 1));
      expect(ringsRect.right, greaterThan(cardRect.right - 40));

      // 展开恢复全貌，再收起仍是记住的双圆环。
      await tester.tap(
          find.byKey(const ValueKey<String>('home-traffic-collapse-toggle')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.homeTrafficCollapsed, isFalse);
      expect(find.byKey(const ValueKey<String>('traffic-packet-river-panel')),
          findsOneWidget);
      expect(find.byKey(const ValueKey<String>('traffic-live-flow-card')),
          findsOneWidget);
      await tester.tap(
          find.byKey(const ValueKey<String>('home-traffic-collapse-toggle')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.homeTrafficCollapsed, isTrue);
      expect(find.byKey(const ValueKey<String>('traffic-collapsed-dual-rings')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });

    testWidgets('窄屏大字号四样式无溢出', (WidgetTester tester) async {
      feedConnectedData();
      controller.setHomeTrafficCollapsed(true);
      await pumpCard(
        tester,
        physicalSize: const Size(640, 4200),
        textScale: 1.6,
      );
      const Map<HomeTrafficCollapsedStyle, String> keys =
          <HomeTrafficCollapsedStyle, String>{
        HomeTrafficCollapsedStyle.fiveTiles: 'traffic-collapsed-four-tiles',
        HomeTrafficCollapsedStyle.rateHero: 'traffic-collapsed-rate-hero',
        HomeTrafficCollapsedStyle.miniRiver: 'traffic-collapsed-mini-river',
        HomeTrafficCollapsedStyle.dualRings: 'traffic-collapsed-dual-rings',
      };
      for (final MapEntry<HomeTrafficCollapsedStyle, String> entry
          in keys.entries) {
        controller.setHomeTrafficCollapsedStyle(entry.key);
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byKey(ValueKey<String>(entry.value)), findsOneWidget,
            reason: entry.key.name);
        expect(tester.takeException(), isNull, reason: entry.key.name);
      }
      await finish(tester);
    });

    testWidgets('英文窄屏大字号展开与折叠无溢出', (WidgetTester tester) async {
      feedConnectedData();
      await pumpCard(
        tester,
        language: 'en',
        physicalSize: const Size(640, 4200),
        textScale: 1.6,
      );
      expect(find.text('Traffic & Session'), findsOneWidget);
      expect(tester.takeException(), isNull);
      controller
          .setHomeTrafficCollapsedStyle(HomeTrafficCollapsedStyle.dualRings);
      controller.setHomeTrafficCollapsed(true);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey<String>('traffic-collapsed-dual-rings')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });

    testWidgets('未连接折叠不编造数据', (WidgetTester tester) async {
      controller.setHomeTrafficCollapsed(true);
      await pumpCard(tester);
      expect(find.byKey(const ValueKey<String>('traffic-collapsed-four-tiles')),
          findsOneWidget);
      expect(find.textContaining('未连接'), findsWidgets);
      expect(find.text('↓ 0 B/s'), findsOneWidget);
      expect(find.text('↑ 0 B/s'), findsOneWidget);
      expect(find.text('—'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  });
}
