// Screenshot harness (not shipped, CI-excluded like the other
// *_screenshot_test.dart files): renders the 指定节点 banner +
// auto-located list and the 链路追踪 app-history chips at phone
// size to PNG goldens for visual self-check. Run:
//   flutter test --update-goldens test/trace_locate_screenshot_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/widgets/node_picker.dart';
import 'package:skylane/ui/widgets/pool_expansion_panel.dart';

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

ExitNode _node(int i) => ExitNode(
      id: 'n$i',
      name: '日本东京 · 节点 ${i.toString().padLeft(2, '0')}',
      regionCode: 'JP',
      regionName: '日本',
      city: '东京',
      protocol: 'VLESS',
      latencyMs: 40 + i,
      jitterMs: 0,
      lossPercent: 0,
      score: 80,
      loadPercent: 0,
      uptimePercent: 0,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '',
      sourceName: '订阅节点',
      latencyLabel: '${40 + i} ms',
    );

void main() {
  setUpAll(() async {
    await _loadFonts();
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  testWidgets('manual node picker: banner + auto-located pick',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        home: Scaffold(
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text('手动指定节点',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  const Text('选择节点（Proxy · 40 个）'),
                  const SizedBox(height: 12),
                  NodePickerList(
                    nodes: <ExitNode>[for (int i = 1; i <= 40; i++) _node(i)],
                    selectedId: 'n35',
                    poolName: 'Proxy',
                    onSelected: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/trace_locate_picker.png'),
    );
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('pool panel current banner', (WidgetTester tester) async {
    final AppController app = AppController();
    addTearDown(app.dispose);
    app.state.manualNodes.addAll(<ProxyNode>[
      for (int i = 1; i <= 6; i++)
        ProxyNode(
          id: 'n$i',
          name: '日本东京 · 节点 ${i.toString().padLeft(2, '0')}',
          protocol: ProxyProtocol.vless,
          server: 'n$i.example.com',
          port: 443,
          uuid: '00000000-0000-4000-8000-000000000001',
          region: 'JP',
        ),
    ]);
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        home: Scaffold(
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(18),
              child: PoolExpansionPanel(
                group: const ExitGroup(
                  id: 'pool-main',
                  name: 'Proxy',
                  purpose: '',
                  mode: '手动选择',
                  candidateIds: <String>['n1', 'n2', 'n3', 'n4', 'n5', 'n6'],
                  selectedExitId: 'n4',
                  ruleCount: 0,
                  description: '',
                ),
                nodes: <ExitNode>[for (int i = 1; i <= 6; i++) _node(i)],
                isPool: false,
                connected: false,
                controller: app,
                onEditPool: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/trace_locate_pool.png'),
    );
  });

  testWidgets('trace app history chips', (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    addTearDown(engine.dispose);
    addTearDown(app.dispose);
    app.state.settings.traceAppHistory.addAll(const <TraceAppHistoryEntry>[
      TraceAppHistoryEntry(name: '微信', packageName: 'com.tencent.mm'),
      TraceAppHistoryEntry(name: '哔哩哔哩', packageName: 'tv.danmaku.bili'),
      TraceAppHistoryEntry(
          name: 'Telegram', packageName: 'org.telegram.messenger'),
    ]);
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        home: Scaffold(
          body: StrategyPage(engine: engine, controller: app, traceOnly: true),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/trace_app_history.png'),
    );
  });
}
