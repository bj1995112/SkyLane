import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';

Future<void> _fonts() async {
  final Uint8List cjk =
      await File('/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc')
          .readAsBytes();
  for (final String f in <String>[
    'Inter',
    'Roboto',
    'PingFang SC',
    'sans-serif'
  ]) {
    final FontLoader l = FontLoader(f)
      ..addFont(Future<ByteData>.value(ByteData.sublistView(cjk)));
    await l.load();
  }
  final File icons = File(
      '../../tools/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (icons.existsSync()) {
    final FontLoader l = FontLoader('MaterialIcons')
      ..addFont(Future<ByteData>.value(
          ByteData.sublistView(await icons.readAsBytes())));
    await l.load();
  }
}

ProxyNode _n(String id, String name) => ProxyNode(
    id: id,
    name: name,
    protocol: ProxyProtocol.vless,
    server: '$id.example.com',
    port: 443,
    uuid: '00000000-0000-4000-8000-000000000001',
    region: 'HK');

FlowPolicy _r(String id, String name, String pool,
        {bool enabled = true, bool shared = false, String? pin}) =>
    FlowPolicy(
      id: id,
      name: name,
      flowClass: FlowClass(id: 'c-$id', name: name),
      poolId: pool,
      enabled: enabled,
      sharedExit: shared,
      selectorType: pin == null ? SelectorType.auto : SelectorType.manual,
      selectedNodeId: pin,
    );

void main() {
  setUpAll(() async {
    await _fonts();
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events =
        MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });
  testWidgets('exit kinds', (tester) async {
    final AppController app = AppController();
    app.state.manualNodes
        .addAll(<ProxyNode>[_n('n1', '香港 01'), _n('n2', '日本 01')]);
    app.state.activeProfile = RoutingProfile(
      id: 'p',
      name: '测试',
      pools: <ExitPool>[
        ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true),
        ExitPool(
            id: 'pool-a',
            name: 'AI 专属出口',
            includeAll: true,
            originRuleId: 'a',
            generatedByRule: true),
        ExitPool(
            id: 'pool-b',
            name: '流媒体出口',
            includeAll: true,
            originRuleId: 'b',
            generatedByRule: true),
      ],
      policies: <FlowPolicy>[
        _r('a', 'AI 服务', 'pool-a'),
        _r('b', '流媒体', 'pool-b', enabled: false),
        _r('c', '社交', 'pool-proxy', shared: true),
        _r('d', '游戏', 'pool-proxy', pin: 'n1'),
      ],
      finalPoolId: 'pool-proxy',
    );
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(780, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      home: Scaffold(
          body: SubscriptionsPage(
              controller: app,
              engine: engine,
              askImportScope: true,
              onAskImportScopeChanged: (_) {})),
    ));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.textContaining('出口 ·'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('预置模板'), findsNothing);
    // Disabled dedicated pool hidden by default; the
    // 显示已停用 switch reveals it greyed.
    expect(find.textContaining('规则已关闭 · 不测速'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('show-disabled-pools')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('规则已关闭 · 不测速'), findsWidgets);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/exit_core_proxy.png'));
  });
}
