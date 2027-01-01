// Screenshot harness (CI-excluded *_screenshot_test.dart):
// unified pool template batch — home other-route pool card
// expanded in place, rule-designated complete pool panel,
// shared probe URL field, chain all-nodes picker.
// Run: flutter test --update-goldens \
//   test/pool_template_screenshot_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/widgets/chain_hops_editor.dart';
import 'package:skylane/ui/widgets/pool_expansion_panel.dart';
import 'package:skylane/ui/widgets/probe_url_field.dart';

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

ProxyNode _node(String id, String name, String region) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-0000-0000-00000000000$id',
      region: region,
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

  testWidgets('home pool card expanded = proxy template',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('1', '香港 01 · 专线', 'HK'),
      _node('2', '日本东京 01 · 流媒体优化长名称节点', 'JP'),
      _node('3', '美国洛杉矶 01', 'US'),
    ];
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        '1': (ms: 66, error: null),
        '2': (ms: 88, error: null),
        '3': (ms: 180, error: null),
      },
      source: 'urltest',
    );
    controller.setHomeCards(<String>[HomeCards.exit]);
    engine.applyProfile(
      engine.profile.copyWith(
        finalPoolId: 'pool-proxy',
        finalDirect: false,
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true),
          ExitPool(
            id: 'pool-stream',
            name: '流媒体池',
            includeAll: true,
            selectorType: SelectorType.loadBalance,
          ),
        ],
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'rule-stream',
            name: '流媒体',
            flowClass: FlowClass(id: 'class-stream', name: '流媒体'),
            poolId: 'pool-stream',
          ),
        ],
      ),
    );
    engine.setNodes(nodes);
    tester.view.physicalSize = const Size(780, 2600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        home: Scaffold(
          body: DashboardPage(
            engine: engine,
            controller: controller,
            exits: <ExitNode>[
              for (final ProxyNode node in nodes)
                exitNodeOf(
                  node,
                  sourceName: '测试订阅',
                  latency: controller.latencyOf(node.id),
                ),
            ],
            selectedExit: exitNodeOf(
              nodes[0],
              sourceName: '测试订阅',
              latency: controller.latencyOf(nodes[0].id),
            ),
            onToggleConnection: () async {},
            onExitSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
      matching: find.text('流媒体池'),
    ));
    await tester.pump(const Duration(milliseconds: 600));
    // Bottom-bar 测速 primary; panel repeats no 测速本池 capsule.
    expect(find.text('测速本池'), findsNothing);
    expect(find.text('测速'), findsWidgets);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/current_home_pool_expanded.png'),
    );
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('rule designated panel + shared probe field + chain picker',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('1', '香港 01 · 专线入口长名称节点', 'HK'),
      _node('2', '日本东京 01', 'JP'),
      _node('3', '美国洛杉矶 01', 'US'),
    ];
    controller.state.manualNodes.addAll(nodes);
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        '1': (ms: 66, error: null),
        '2': (ms: 88, error: null),
        '3': (ms: 180, error: null),
      },
      source: 'urltest',
    );
    final ExitPool pool = ExitPool(
      id: 'pool-a',
      name: 'Proxy',
      nodeIds: <String>['1', '2', '3'],
      includeDirect: true,
      includeReject: true,
    );
    engine.setProfile(engine.profile.copyWith(
      pools: <ExitPool>[pool],
      finalPoolId: 'pool-a',
    ));
    engine.setNodes(nodes);
    final TextEditingController urlController = TextEditingController(
      text: 'https://www.gstatic.com/generate_204',
    );
    addTearDown(urlController.dispose);
    tester.view.physicalSize = const Size(780, 3600);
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    '规则指定节点（对应池完整模板）',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  PoolExpansionPanel(
                    group: exitGroupForPool(
                      pool: pool,
                      members: nodes,
                      candidates: nodes,
                      selectedNodeId: '1',
                      ruleCount: 1,
                      policiesEnabled: true,
                    ),
                    nodes: <ExitNode>[
                      for (final ProxyNode n in nodes)
                        exitNodeOf(
                          n,
                          sourceName: '测试订阅',
                          latency: controller.latencyOf(n.id),
                        ),
                    ],
                    isPool: true,
                    connected: false,
                    controller: controller,
                    engine: engine,
                    onEditPool: () {},
                    onSpeedTestGroup: () {},
                    selectionOverrideId: '1',
                    onSelectionOverride: (_) {},
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    '测速网址（设置 / 编辑池同一组件）',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  ProbeUrlField(
                    fieldKey: const ValueKey<String>('shot-probe-field'),
                    presetsKey: const ValueKey<String>('shot-probe-presets'),
                    controller: urlController,
                    label: '本池测速网址（可选）',
                    hint: '留空跟随全局',
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    '链式前置（全部节点模板）',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  ChainHopsEditor(
                    enabled: true,
                    onEnabledChanged: (_) {},
                    hops: const <ChainHop>[ChainHop.node('1')],
                    onHopsChanged: (_) {},
                    pools: <ExitPool>[pool],
                    membersOf: engine.poolMembers,
                    nodes: nodes,
                    exitLabel: 'Proxy',
                    selfFrontNames: const <String>[],
                    controller: controller,
                    latencyOf: controller.latencyOf,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    // Expand the chain all-nodes picker.
    await tester.ensureVisible(find.text('更换'));
    await tester.tap(find.text('更换'));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/current_rule_panel_probe_chain.png'),
    );
    await tester.pump(const Duration(seconds: 3));
  });
}
