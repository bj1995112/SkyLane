// Home current-exit card: smart score (latency + failure rate),
// mode segment （自动/智能/手动） switching the primary pool for
// real, manual inline list search + latency order + pin, and
// one-tap 恢复自动选择.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';

ProxyNode _node(String id, String name, String region) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-0000-0000-00000000000$id',
      region: region,
    );

NodeLatency _latency(List<int?> samples) => NodeLatency(
      latencyMs: samples.last,
      checkedAt: DateTime(2026, 12, 29),
      source: 'urltest',
      history: <NodeLatencySample>[
        for (int i = 0; i < samples.length; i++)
          NodeLatencySample(
            checkedAt: DateTime(2026, 12, 29, 0, i),
            latencyMs: samples[i],
            source: 'urltest',
            error: samples[i] == null ? '超时' : null,
          ),
      ],
    );

void main() {
  test('smart score: failure rate drags a fast-but-flaky node down', () {
    final NodeLatency steady = _latency(<int?>[100, 110, 105, 100]);
    final NodeLatency flaky = _latency(<int?>[60, null, 55, null, 60]);
    final NodeLatency dead = _latency(<int?>[null, null]);
    final NodeLatency untested = NodeLatency();

    expect(steady.failureRate, 0);
    expect(flaky.failureRate, closeTo(0.4, 0.001));
    expect(dead.failureRate, 1);
    expect(untested.failureRate, isNull);
    expect(untested.smartScore, isNull);
    expect(dead.smartScore, 0);
    // Flaky is faster on average yet scores below the steady node.
    expect(flaky.smartScore, lessThan(steady.smartScore!));
    expect(steady.smartScore, greaterThan(80));
    // Latest failure caps the score even with good history.
    final NodeLatency justDied = _latency(<int?>[80, 85, null]);
    expect(justDied.smartScore, lessThanOrEqualTo(35));
  });

  testWidgets('exit card: info, mode switch, manual pin, restore auto',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('1', '香港 01', 'HK'),
      _node('2', '日本 01', 'JP'),
      _node('3', '美国 01', 'US'),
    ];
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        '1': (ms: 90, error: null),
        '2': (ms: 60, error: null),
        '3': (ms: 180, error: null),
      },
      source: 'urltest',
    );
    controller.setHomeCards(<String>[HomeCards.exit]);
    // After controller writes: its notify syncs engine nodes from
    // the (empty) data layer, so seed engine nodes last.
    engine.setNodes(nodes);

    ExitNode? picked;
    tester.view.physicalSize = const Size(780, 3000);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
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
              nodes.first,
              sourceName: '测试订阅',
              latency: controller.latencyOf(nodes.first.id),
            ),
            onToggleConnection: () async {},
            onExitSelected: (ExitNode exit) {
              picked = exit;
              // No controller write here: it would sync engine
              // nodes from the empty data layer in this harness.
              engine.setPoolSelector(
                'pool-proxy',
                selectorType: SelectorType.manual,
                selectedNodeId: exit.id,
              );
            },
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    ExitPool pool() =>
        engine.profile.pools.firstWhere((ExitPool p) => p.id == 'pool-proxy');

    // Auto by default: full info, predicted fastest labelled 预计.
    expect(pool().selectorType, SelectorType.auto);
    expect(find.text('当前出口'), findsOneWidget);
    expect(find.text('日本 01'), findsOneWidget);
    expect(find.textContaining('出口池 Proxy'), findsOneWidget);
    expect(find.textContaining('场景'), findsWidgets);
    expect(find.textContaining('预计 · 延迟最低'), findsOneWidget);
    expect(find.textContaining('智能评分'), findsOneWidget);
    expect(find.text('测速'), findsOneWidget);

    // Switch to 智能： pool really changes.
    await tester.tap(find.text('智能'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(pool().selectorType, SelectorType.smart);
    expect(find.textContaining('预计 · 评分最高'), findsOneWidget);

    // Switch to 手动： pins the displayed node, list expands in
    // latency order (60 < 90 < 180).
    await tester.tap(find.text('手动'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(pool().selectorType, SelectorType.manual);
    expect(pool().selectedNodeId, '2');
    expect(find.text('恢复自动选择'), findsOneWidget);
    final double jpY = tester.getTopLeft(find.text('日本 01').last).dy;
    final double hkY = tester.getTopLeft(find.text('香港 01')).dy;
    final double usY = tester.getTopLeft(find.text('美国 01')).dy;
    expect(jpY, lessThan(hkY));
    expect(hkY, lessThan(usY));

    // Search filters the manual list.
    await tester.enterText(find.byType(TextField), '美国');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('美国 01'), findsOneWidget);
    expect(find.text('香港 01'), findsNothing);

    // Pin the searched node.
    await tester.tap(find.text('美国 01'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(pool().selectedNodeId, '3');
    expect(picked?.id, '3');

    // One-tap restore auto.
    await tester.tap(find.text('恢复自动选择'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(pool().selectorType, SelectorType.auto);
    expect(find.text('恢复自动选择'), findsNothing);
  });
}
