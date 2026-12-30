// Screenshot harness (not shipped, CI-excluded like the other
// *_screenshot_test.dart files): home other-route white-base
// colourful mini-cards （下次测速小字 / 手动池无下次） and the
// unified node-picker template in ordered multi-pick mode.
// Run: flutter test --update-goldens \
//   test/unified_picker_screenshot_test.dart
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
import 'package:skylane/ui/widgets/node_picker.dart';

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

ExitNode _exit(String id, String name, String region, int ms) => ExitNode(
      id: id,
      name: name,
      regionCode: region,
      regionName: region == 'JP' ? '日本' : '中国香港',
      city: '',
      protocol: 'VLESS',
      latencyMs: ms,
      jitterMs: 0,
      lossPercent: 0,
      score: 80,
      loadPercent: 0,
      uptimePercent: 0,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '',
      sourceName: '测试订阅',
      latencyLabel: ms <= 0 ? '未测速' : '$ms ms',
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

  testWidgets('home other routes: white colourful cards, next probe',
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
    FlowPolicy policy(
      String id,
      String name,
      String poolId, {
      SelectorType selector = SelectorType.auto,
      String? selected,
    }) =>
        FlowPolicy(
          id: id,
          name: name,
          flowClass: FlowClass(id: 'class-$id', name: name),
          poolId: poolId,
          selectorType: selector,
          selectedNodeId: selected,
        );
    engine.applyProfile(
      engine.profile.copyWith(
        finalPoolId: 'pool-proxy',
        finalDirect: false,
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true),
          ExitPool(id: 'pool-stream', name: '流媒体池', includeAll: true),
          ExitPool(
            id: 'pool-manual',
            name: '手动池',
            includeAll: true,
            selectorType: SelectorType.manual,
            selectedNodeId: '1',
          ),
          ExitPool(
            id: 'pool-smart',
            name: '智能池',
            includeAll: true,
            selectorType: SelectorType.smart,
          ),
        ],
        policies: <FlowPolicy>[
          policy('rule-stream', '流媒体', 'pool-stream'),
          policy('rule-manual-pool', '手动路线', 'pool-manual'),
          policy('rule-smart', '智能路线', 'pool-smart'),
          policy('rule-pinned', '我的自定义规则', 'pool-proxy',
              selector: SelectorType.manual, selected: '3'),
        ],
      ),
    );
    engine.setNodes(nodes);
    tester.view.physicalSize = const Size(780, 2400);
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
    await tester.pump();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/unified_home_other_routes.png'),
    );
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('unified picker: ordered multi-pick + special rows',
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
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text('新建代理链',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  const Text('点选添加一跳（再点一次移除，顺序即跳序）'),
                  const SizedBox(height: 12),
                  SpecialNodePickerRow(
                    label: '直连 DIRECT',
                    detail: '手动固定直连，不经代理',
                    picked: false,
                    onTap: () {},
                  ),
                  NodePickerList(
                    nodes: <ExitNode>[
                      _exit('hk1', '香港 01', 'HK', 66),
                      _exit('jp1', '日本 01', 'JP', 88),
                      _exit('jp2', '日本 02', 'JP', 0),
                      _exit('hk2', '香港 02', 'HK', 0),
                    ],
                    selectedId: null,
                    selectedOrder: const <String>['hk1', 'jp1'],
                    currentTitle: '已选跳序',
                    locateLabel: '定位首跳',
                    bannerSubtitle: '香港 01 → 日本 01',
                    onToggleSelected: (_) {},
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
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/unified_picker_multi.png'),
    );
    await tester.pump(const Duration(seconds: 3));
  });
}
