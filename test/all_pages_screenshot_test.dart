// All-pages screenshot harness (not shipped): renders every page and
// sub-page at phone size to PNG goldens under test/goldens/all/.
// Run: flutter test --update-goldens test/all_pages_screenshot_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_shell.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/strategy_page.dart';

AppController _seededApp() {
  final AppController app = AppController();
  ProxyNode node(String id, String name, ProxyProtocol p, String region) =>
      ProxyNode(
        id: id,
        name: name,
        protocol: p,
        server: '$id.example.com',
        port: 443,
        uuid: '00000000-0000-0000-0000-000000000001',
        password: 'pw',
        region: region,
        subscriptionId: 'sub1',
      );
  final List<ProxyNode> nodes = <ProxyNode>[
    node('hk1', '香港高速01|BGP', ProxyProtocol.vless, 'HK'),
    node('hk2', '香港高速02|BGP', ProxyProtocol.hysteria2, 'HK'),
    node('jp1', '日本高速01|BGP|CTCUCM', ProxyProtocol.vless, 'JP'),
    node('jp2', '日本专线01|BGP|流媒体', ProxyProtocol.hysteria2, 'JP'),
    node('sg1', '新加坡01', ProxyProtocol.trojan, 'SG'),
    node('tw1', '台湾01', ProxyProtocol.shadowsocks, 'TW'),
    node('us1', '美国洛杉矶01', ProxyProtocol.vless, 'US'),
    node('us2', '美国圣何塞02', ProxyProtocol.tuic, 'US'),
  ];
  app.state.subscriptions.add(Subscription(
    id: 'sub1',
    name: '示例机场',
    url: 'https://example.com/sub?token=demo',
    nodes: nodes,
    lastUpdatedAt: DateTime(2026, 11, 1, 9, 30),
  ));
  app.state.metaBySubscriptionId['sub1'] = SubscriptionMeta(
    usedBytes: 42 * 1024 * 1024 * 1024,
    totalBytes: 200 * 1024 * 1024 * 1024,
    expiresAt: DateTime(2027, 6, 1),
    formatLabel: 'Clash',
    containsStrategy: true,
  );
  final RoutingProfile templateProfile = recommendedProfile();
  app.state.subscriptionTemplates.add(SubscriptionTemplate(
    id: 'sub-template-sub1',
    subscriptionId: 'sub1',
    name: '示例机场',
    profile: RoutingProfile.fromJson(templateProfile.toJson()
      ..['id'] = 'sub-template-sub1'
      ..['name'] = '示例机场'),
    updatedAt: DateTime(2026, 11, 1, 9, 30),
  ));
  app.state.nodeLatencies.addAll(<String, NodeLatency>{
    'hk1': NodeLatency(latencyMs: 38, checkedAt: DateTime(2026, 11, 1)),
    'jp1': NodeLatency(latencyMs: 72, checkedAt: DateTime(2026, 11, 1)),
    'sg1': NodeLatency(latencyMs: 96, checkedAt: DateTime(2026, 11, 1)),
    'us1': NodeLatency(latencyMs: 168, checkedAt: DateTime(2026, 11, 1)),
  });
  return app;
}

late AppController _appController;
late EngineController _engine;

Future<void> _loadFonts() async {
  final Uint8List cjk = await File(
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
  ).readAsBytes();
  final Uint8List cjkBold = await File(
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
  ).readAsBytes();
  for (final String family in <String>[
    'Space Grotesk',
    'Inter',
    'JetBrains Mono',
    'Roboto',
    'PingFang SC',
    'sans-serif',
  ]) {
    final FontLoader loader = FontLoader(family)
      ..addFont(Future<ByteData>.value(ByteData.sublistView(cjk)))
      ..addFont(Future<ByteData>.value(ByteData.sublistView(cjkBold)));
    await loader.load();
  }
  final File icons = File(
    '../../tools/flutter/bin/cache/artifacts/material_fonts/'
    'MaterialIcons-Regular.otf',
  );
  if (icons.existsSync()) {
    final Uint8List bytes = await icons.readAsBytes();
    final FontLoader loader = FontLoader('MaterialIcons')
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  }
}

Widget _app(ThemeMode mode) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.light(),
    darkTheme: AppTheme.dark(),
    themeMode: mode,
    home: AppShell(
      appController: _appController,
      engine: _engine,
      themeMode: mode,
      onThemeModeChanged: (_) {},
    ),
  );
}

Future<void> _shot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 500));
  await expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('goldens/all/$name.png'),
  );
}

Future<void> _tapText(WidgetTester tester, String text,
    {bool last = true}) async {
  final Finder f = last ? find.text(text).last : find.text(text).first;
  await tester.ensureVisible(f);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(f, warnIfMissed: false);
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  setUpAll(() async {
    await _loadFonts();
    _appController = _seededApp();
    _engine = EngineController(app: _appController);
    const MethodChannel methods = MethodChannel('com.bj1995112.skylane/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events =
        MethodChannel('com.bj1995112.skylane/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  Future<void> start(WidgetTester tester, ThemeMode mode) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(mode));
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('home light+dark', (WidgetTester tester) async {
    await start(tester, ThemeMode.light);
    await _shot(tester, 'home_light');
    await start(tester, ThemeMode.dark);
    await _shot(tester, 'home_dark');
  });

  testWidgets('proxy segments', (WidgetTester tester) async {
    await start(tester, ThemeMode.light);
    await _tapText(tester, '代理');
    await _shot(tester, 'proxy_subscriptions');
    await _tapText(tester, '分组 · 1', last: false);
    await _shot(tester, 'proxy_groups');
    await _tapText(tester, '全部 · 8', last: false);
    await _shot(tester, 'proxy_all');
  });

  testWidgets('strategy overview + subpages', (WidgetTester tester) async {
    await start(tester, ThemeMode.light);
    await _tapText(tester, '策略');
    await _shot(tester, 'strategy_overview');
    await tester.drag(find.byType(ListView).first, const Offset(0, -620));
    await tester.pump(const Duration(milliseconds: 500));
    await _shot(tester, 'strategy_templates');
    for (final (String label, String name) in <(String, String)>[
      ('出口池', 'strategy_pools'),
      ('规则集', 'strategy_rulesets'),
      ('自定义规则', 'strategy_custom'),
      ('流分类', 'strategy_classes'),
      ('流行为', 'strategy_behaviours'),
      ('流策略', 'strategy_policies'),
      ('路由链', 'strategy_chain'),
      ('命中分析', 'strategy_hits'),
      ('匹配模拟', 'strategy_simulator'),
    ]) {
      // Render each sub-page directly: overview tiles sit below the
      // fold and tap navigation in the harness is unreliable.
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        home: Scaffold(
          body: StrategyPage(
            key: ValueKey<String>(label),
            engine: _engine,
            initialSubPage: label,
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, name);
    }
  });

  testWidgets('strategy overview dark', (WidgetTester tester) async {
    await start(tester, ThemeMode.dark);
    await _tapText(tester, '策略');
    await _shot(tester, 'strategy_overview_dark');
  });

  testWidgets('insights tools settings network', (WidgetTester tester) async {
    await start(tester, ThemeMode.light);
    await _tapText(tester, '洞察');
    await _shot(tester, 'insights');
    await _tapText(tester, '工具');
    await _shot(tester, 'tools');
    // Diagnostics panel pushes 设置 below the fold; scroll it in.
    await tester.drag(find.byType(ListView).first, const Offset(0, -1400));
    await tester.pump(const Duration(milliseconds: 500));
    await _tapText(tester, '设置', last: false);
    await _shot(tester, 'settings');
    // Settings is a bottom drawer now: tap the barrier to close it.
    await tester.tapAt(const Offset(195, 60));
    await tester.pump(const Duration(milliseconds: 500));
    // 网络检测 row now sits below the diagnostics panel; enter via
    // the 网络诊断 tab instead (same page). Scroll back to the top
    // first so the tab row is built again.
    await tester.drag(find.byType(ListView).first, const Offset(0, 1600));
    await tester.pump(const Duration(milliseconds: 500));
    await _tapText(tester, '网络诊断', last: false);
    await _tapText(tester, '打开网络检测', last: false);
    await _shot(tester, 'network');
  });

  testWidgets('insights dark', (WidgetTester tester) async {
    await start(tester, ThemeMode.dark);
    await _tapText(tester, '洞察');
    await _shot(tester, 'insights_dark');
  });
}
