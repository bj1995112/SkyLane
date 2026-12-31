// Local golden harness (excluded from CI like the other
// screenshot tests): home page in three states — disconnected
// with nodes, disconnected with no subscription/nodes, and
// connected — so the disconnected card colours can be checked
// against the cream theme and the connected 定版 colours.
// Run: flutter test --update-goldens \
//   test/home_disconnected_screenshot_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';

Future<void> _loadFonts() async {
  final File cjk =
      File('/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
  if (!cjk.existsSync()) return;
  final Uint8List bytes = await cjk.readAsBytes();
  for (final String family in <String>[
    'Space Grotesk',
    'Inter',
    'Roboto',
    'PingFang SC',
    'sans-serif',
  ]) {
    final FontLoader loader = FontLoader(family)
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  }
  final File icons = File(
    '../../tools/flutter/bin/cache/artifacts/material_fonts/'
    'MaterialIcons-Regular.otf',
  );
  if (icons.existsSync()) {
    final Uint8List iconBytes = await icons.readAsBytes();
    final FontLoader loader = FontLoader('MaterialIcons')
      ..addFont(Future<ByteData>.value(ByteData.sublistView(iconBytes)));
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

Future<(EngineController, AppController)> _pumpHome(
  WidgetTester tester, {
  required bool withNodes,
  required bool connected,
}) async {
  final AppController controller = AppController();
  final EngineController engine = EngineController(
    app: controller,
    store: MemoryEngineStateStore(),
  );
  final List<ProxyNode> nodes = withNodes
      ? <ProxyNode>[
          _node('1', '香港 01', 'HK'),
          _node('2', '日本 01', 'JP'),
          _node('3', '美国 01', 'US'),
        ]
      : const <ProxyNode>[];
  if (withNodes) {
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        '1': (ms: 90, error: null),
        '2': (ms: 60, error: null),
        '3': (ms: 180, error: null),
      },
      source: 'urltest',
    );
    // Seed engine nodes last: controller writes sync engine
    // nodes from the (empty) data layer.
    engine.setNodes(nodes);
  }
  if (connected) {
    engine.debugIngestKernelEvent(
      const KernelStateEvent(KernelState.running, null),
    );
    engine.debugIngestKernelEvent(
      const KernelTrafficEvent(
        TrafficStats(
          uplinkBytes: 12 * 1024 * 1024,
          downlinkBytes: 96 * 1024 * 1024,
          uplinkBps: 420 * 1024,
          downlinkBps: 3 * 1024 * 1024,
          connectionsIn: 8,
          connectionsOut: 8,
        ),
      ),
    );
  }
  tester.view.physicalSize = const Size(780, 5600);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    SkyL10n(
      language: 'zh-Hans',
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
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
            selectedExit: nodes.isEmpty
                ? null
                : exitNodeOf(
                    nodes.first,
                    sourceName: '测试订阅',
                    latency: controller.latencyOf(nodes.first.id),
                  ),
            onToggleConnection: () async {},
            onExitSelected: (_) {},
            onOpenInsights: (_) {},
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 500));
  return (engine, controller);
}

/// Gradient colours of the keyed panel container.
List<Color> _panelColors(WidgetTester tester, String key) {
  final Container panel = tester.widget<Container>(
    find.byKey(ValueKey<String>(key)),
  );
  final BoxDecoration decoration = panel.decoration! as BoxDecoration;
  return decoration.gradient!.colors;
}

Future<void> _finish(
  WidgetTester tester,
  (EngineController, AppController) owners,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  owners.$1.dispose();
  owners.$2.dispose();
  await tester.pump();
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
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
    await _loadFonts();
  });

  testWidgets('home disconnected with nodes', (WidgetTester tester) async {
    final owners = await _pumpHome(tester, withNodes: true, connected: false);
    // Disconnected panels follow the cream palette (light
    // muted surfaces), not the connected dark navy.
    for (final String key in <String>[
      'traffic-packet-river-panel',
      'traffic-live-flow-card',
    ]) {
      for (final Color color in _panelColors(tester, key)) {
        expect(color.computeLuminance(), greaterThan(0.7), reason: key);
      }
    }
    expect(find.text('未连接 · 河流静止'), findsOneWidget);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/home_disconnected_nodes.png'),
    );
    await _finish(tester, owners);
  });

  testWidgets('home disconnected no subscription', (WidgetTester tester) async {
    final owners = await _pumpHome(tester, withNodes: false, connected: false);
    // No-subscription guidance stays, panels stay light.
    expect(find.text('尚未导入节点'), findsOneWidget);
    for (final Color color in _panelColors(tester, 'traffic-live-flow-card')) {
      expect(color.computeLuminance(), greaterThan(0.7));
    }
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/home_disconnected_empty.png'),
    );
    await _finish(tester, owners);
  });

  testWidgets('home connected with nodes', (WidgetTester tester) async {
    final owners = await _pumpHome(tester, withNodes: true, connected: true);
    // Connected 定版 dark panels are unchanged.
    expect(
      _panelColors(tester, 'traffic-packet-river-panel'),
      const <Color>[Color(0xFF3B2F8F), Color(0xFF17142E)],
    );
    expect(
      _panelColors(tester, 'traffic-live-flow-card'),
      const <Color>[Color(0xFF241F4E), Color(0xFF1479A8)],
    );
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/home_connected_nodes.png'),
    );
    await _finish(tester, owners);
  });
}
