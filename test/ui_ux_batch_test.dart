// UI/UX/English batch: node-list paging caps, home empty-state
// navigation, entry convergence (no preview diagnostics tab,
// renamed log/speed entries, strategy entries up front, real
// flow-class count), settings as a full page, segmented-control
// internal translation, semantics + 44px touch targets, and
// 320px / large-text overflow checks.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/pages/insights_page.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';
import 'package:skylane/ui/pages/tools_page.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
      region: 'HK',
      subscriptionId: 'sub1',
    );

AppController _appWithNodes(int count) {
  final AppController app = AppController();
  app.state.subscriptions.add(Subscription(
    id: 'sub1',
    name: '测试订阅',
    url: 'https://example.com/sub',
    nodes: <ProxyNode>[
      for (int i = 0; i < count; i++)
        _node('n$i', '节点 ${i.toString().padLeft(3, '0')}'),
    ],
    lastUpdatedAt: DateTime(2026, 12, 1),
  ));
  return app;
}

Widget _wrap(Widget child, {String language = 'zh-Hans'}) => MaterialApp(
      theme: AppTheme.light(),
      home: SkyL10n(language: language, child: Scaffold(body: child)),
    );

void main() {
  setUpAll(() {
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  testWidgets('segmented capsule translates internally, 44px, semantics',
      (WidgetTester tester) async {
    String selected = '订阅 · 3';
    await tester.pumpWidget(_wrap(
      StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) =>
            SegmentedCapsule(
          options: const <String>['订阅 · 3', '分组 · 2', '全部 · 9'],
          selected: selected,
          onSelected: (String v) => setState(() => selected = v),
        ),
      ),
      language: 'en',
    ));
    expect(find.text('Subscriptions · 3'), findsOneWidget);
    expect(find.text('Groups · 2'), findsOneWidget);
    expect(find.text('All · 9'), findsOneWidget);
    expect(tester.getSize(find.byType(SegmentedCapsule)).height,
        greaterThanOrEqualTo(44));
    final SemanticsHandle handle = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.text('Subscriptions · 3')),
      matchesSemantics(
        label: 'Subscriptions · 3',
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        hasTapAction: true,
        isFocusable: true,
        hasFocusAction: true,
      ),
    );
    handle.dispose();
    await tester.tap(find.text('All · 9'));
    await tester.pump();
    expect(selected, '全部 · 9');
  });

  testWidgets('choice chips are 44px with selected semantics',
      (WidgetTester tester) async {
    await tester.pumpWidget(_wrap(ChoiceChips(
      options: const <String>['全部', '可用', '收藏'],
      selected: '可用',
      onSelected: (_) {},
    )));
    for (final String label in <String>['全部', '可用', '收藏']) {
      expect(tester.getSize(find.text(label)).height, lessThan(44));
      final Finder chip = find.ancestor(
        of: find.text(label),
        matching: find.byType(InkWell),
      );
      expect(tester.getSize(chip.first).height, greaterThanOrEqualTo(44));
    }
  });

  testWidgets('proxy 全部 nodes page at 60 and grow by page',
      (WidgetTester tester) async {
    final AppController app = _appWithNodes(130);
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(390, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(SubscriptionsPage(
      controller: app,
      engine: engine,
      askImportScope: true,
      onAskImportScopeChanged: (_) {},
    )));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('全部 · 130'));
    await tester.pump(const Duration(milliseconds: 300));
    // 「更多」写汉字，不用 ⋯ 图标。
    expect(find.text('更多'), findsWidgets);
    expect(find.byIcon(Icons.more_horiz), findsNothing);
    await tester.scrollUntilVisible(find.text('显示更多（已显示 60 / 130）'), 800,
        scrollable: find.byType(Scrollable).first);
    // Tight rows leave the button just below the viewport
    // edge after scrollUntilVisible; bring it fully in.
    await tester.ensureVisible(find.text('显示更多（已显示 60 / 130）'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('显示更多（已显示 60 / 130）'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.scrollUntilVisible(find.text('显示更多（已显示 120 / 130）'), 800,
        scrollable: find.byType(Scrollable).first);
    // Taller standard-template node rows put this button under
    // the floating locate capsule at the scroll end; invoke
    // its callback directly (paging logic is what is tested).
    final TextButton moreButton = tester.widget<TextButton>(
      find.ancestor(
        of: find.text('显示更多（已显示 120 / 130）'),
        matching: find.byType(TextButton),
      ),
    );
    moreButton.onPressed!();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('显示更多'), findsNothing);
    final ScrollableState scrollState =
        tester.state<ScrollableState>(find.byType(Scrollable).first);
    for (int i = 0; i < 5; i++) {
      scrollState.position.jumpTo(scrollState.position.maxScrollExtent);
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.textContaining('节点 12'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('home empty exit taps through to proxy',
      (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    bool opened = false;
    app.setHomeExitCollapsed(false);
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(DashboardPage(
      engine: engine,
      controller: app,
      exits: const [],
      selectedExit: null,
      onToggleConnection: () async {},
      onExitSelected: (_) {},
      onOpenProxy: () => opened = true,
    )));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('尚未导入节点'), findsWidgets);
    final Finder emptyExit = find.text('到「代理」页添加订阅或手动节点后，这里会显示默认出口。');
    expect(emptyExit, findsOneWidget);
    await tester.ensureVisible(emptyExit);
    await tester.tap(emptyExit);
    await tester.pump(const Duration(milliseconds: 300));
    expect(opened, isTrue);
    // Flush network-card geo hedge/timeout timers.
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('settings opens as a full page, not a 72% drawer',
      (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(
        builder: (BuildContext context) => Scaffold(
          body: TextButton(
            onPressed: () => showSettingsDrawer(
              context,
              engine: engine,
              controller: app,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    // Renamed groups: logs vs log center, scheduled speed tests.
    expect(find.text('日志与级别'), findsWidgets);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
  });

  testWidgets('strategy: entries above policy list, real class count',
      (WidgetTester tester) async {
    final AppController app = AppController();
    final FlowClass shared = FlowClass(id: 'c1', name: '共享分类');
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试场景',
      policies: <FlowPolicy>[
        FlowPolicy(id: 'a', name: '策略甲', flowClass: shared),
        FlowPolicy(id: 'b', name: '策略乙', flowClass: shared),
        FlowPolicy(
          id: 'c',
          name: '策略丙',
          flowClass: FlowClass(id: 'c2', name: '另一分类'),
        ),
      ],
    );
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(StrategyPage(engine: engine)));
    await tester.pump(const Duration(milliseconds: 300));
    // Merged rule table summary counts enabled policies.
    expect(find.textContaining('启用 3/3 条'), findsOneWidget);
    // Sub-page entries （流量走向） sit above the policy list.
    final double flowY = tester.getTopLeft(find.text('流量走向')).dy;
    final double policyY = tester.getTopLeft(find.text('规则表').last).dy;
    expect(flowY, lessThan(policyY));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tools: no preview diagnostics tab, renamed entries, Beta',
      (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(390, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(ToolsPage(engine: engine, controller: app)));
    await tester.pump(const Duration(milliseconds: 300));
    // 工具页全部折叠：只露三组组头，入口展开才出现。
    expect(find.text('诊断与测速'), findsOneWidget);
    expect(find.text('连接与系统'), findsOneWidget);
    expect(find.text('应用与数据'), findsOneWidget);
    expect(find.text('泄漏检测'), findsNothing);
    expect(find.text('网络诊断'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('tools-group-diag')));
    await tester.pump(const Duration(milliseconds: 300));
    // 泄漏/解锁检测区并入诊断组折叠。
    expect(find.text('泄漏检测'), findsWidgets);
    expect(find.text('解锁检测'), findsWidgets);
    expect(find.text('打开网络诊断'), findsNothing);
    // The 网络诊断 row entry remains (single entry, full page).
    expect(find.text('网络诊断'), findsOneWidget);
    expect(find.text('链路追踪'), findsOneWidget);
    // Node latency + bandwidth merged into one 测速 entry.
    expect(find.text('测速'), findsOneWidget);
    expect(find.text('立即测速全部节点'), findsNothing);
    expect(find.text('带宽测速'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('tools-group-prefs')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('English 为 Beta'), findsOneWidget);
    expect(find.text('账号与云'), findsNothing);
    expect(find.text('解析与系统'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320px wide + 2x text: main pages do not overflow',
      (WidgetTester tester) async {
    final AppController app = _appWithNodes(5);
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final Map<String, Widget> pages = <String, Widget>{
      'dashboard': DashboardPage(
        engine: engine,
        controller: app,
        exits: const [],
        selectedExit: null,
        onToggleConnection: () async {},
        onExitSelected: (_) {},
        onOpenProxy: () {},
      ),
      'proxy': SubscriptionsPage(
        controller: app,
        engine: engine,
        askImportScope: true,
        onAskImportScopeChanged: (_) {},
      ),
      'strategy': StrategyPage(engine: engine),
      'insights': InsightsPage(engine: engine, controller: app),
      'tools': ToolsPage(engine: engine, controller: app),
      'settings': SettingsPage(engine: engine, controller: app),
    };
    for (final MapEntry<String, Widget> page in pages.entries) {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 900),
            textScaler: TextScaler.linear(2.0),
          ),
          child: Scaffold(body: page.value),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull, reason: page.key);
      // Scroll a little so below-fold rows build too.
      final Finder list = find.byType(ListView);
      if (list.evaluate().isNotEmpty) {
        await tester.drag(list.first, const Offset(0, -600));
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull, reason: '${page.key} scrolled');
      }
    }
  });
}
