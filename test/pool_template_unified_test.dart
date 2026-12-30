/// Unified pool template batch: 首页池 = 代理池 card/panel,
/// 规则指定 = corresponding pool panel complete & unchanged
/// (only data scope + member-tap save target differ),
/// 编辑池测速框 = 设置共享 ProbeUrlField (https 204 presets
/// only), 保存经出口测 (fail closed disconnected), and a
/// whole failed round stamps the attempt ledger.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/widgets/pool_card.dart';
import 'package:skylane/ui/widgets/pool_expansion_panel.dart';
import 'package:skylane/ui/widgets/probe_url_field.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      region: 'HK',
      options: const <String, dynamic>{'tls': true},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('probe presets are https 204 only (no msft/captive/http)', () {
    expect(kProbeUrlPresets, hasLength(3));
    for (final String url in kProbeUrlPresets) {
      expect(url, startsWith('https://'));
      expect(url, contains('generate_204'));
      expect(url, isNot(contains('msftconnecttest')));
      expect(url, isNot(contains('captive.apple')));
    }
  });

  test('poolTimingLine: all-failed attempt shows 已测 · 全部失败 · 下次', () {
    final DateTime attempt = DateTime.now().subtract(
      const Duration(minutes: 1),
    );
    final String line = poolTimingLine(
      lastProbeAt: attempt.subtract(const Duration(hours: 2)),
      nextProbeAt: attempt.add(const Duration(minutes: 14)),
      lastAttemptAt: attempt,
      lastAttemptAllFailed: true,
      connected: true,
      compact: true,
    );
    expect(line, contains('已测'));
    expect(line, contains('全部失败'));
    expect(line, contains('下次'));
    expect(line, isNot(contains('测速已到期')));
  });

  test('all-failed round stamps attempt, next from attempt, no补测 loop',
      () async {
    final AppController app = AppController();
    addTearDown(app.dispose);
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('hk1', '香港 01'),
      _node('hk2', '香港 02'),
    ];
    app.state.manualNodes.addAll(nodes);
    final EngineController engine = EngineController(
      app: app,
      store: MemoryEngineStateStore(),
      nodeBatchProbe: (List<ProxyNode> targets) async => <String, ProbeResult>{
        for (final ProxyNode n in targets)
          n.id: const ProbeResult(error: '连接超时'),
      },
    );
    addTearDown(engine.dispose);
    await Future<void>.delayed(Duration.zero);
    engine.setProfile(engine.profile.copyWith(
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-a',
          name: 'PoolA',
          nodeIds: <String>['hk1', 'hk2'],
        ),
      ],
      finalPoolId: 'pool-a',
    ));
    engine.setNodes(nodes);

    // Disconnected save gate fails closed, never direct.
    final ({bool ok, String? error}) gate =
        await engine.probeUrlReachable('https://www.google.com/generate_204');
    expect(gate.ok, isFalse);
    expect(gate.error, contains('未连接'));
    expect(gate.error, contains('经出口'));

    final DateTime before = DateTime.now();
    final PoolProbeSummary summary = await engine.manualProbePool('pool-a');
    expect(summary.ok, 0);
    expect(summary.measured, 2);
    final timing = engine.poolProbeTiming(
      engine.profile.poolById('pool-a')!,
    );
    expect(timing.lastAttemptAllFailed, isTrue);
    expect(timing.lastAttemptAt, isNotNull);
    expect(timing.lastAttemptAt!.isBefore(before), isFalse);
    expect(timing.nextProbeAt, isNotNull);
    expect(
      timing.nextProbeAt!.difference(timing.lastAttemptAt!),
      timing.interval,
    );
    expect(engine.maybeProbePoolOnPickerOpen('pool-a'), isFalse,
        reason: 'just-failed round suppresses immediate补测');
  });

  testWidgets(
      'rule-designated pool panel: complete standard template, '
      'tap writes rule only, pool untouched', (WidgetTester tester) async {
    final AppController controller = AppController();
    addTearDown(controller.dispose);
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('hk1', '香港 01'),
      _node('hk2', '香港 02'),
    ];
    controller.state.manualNodes.addAll(nodes);
    final EngineController engine = EngineController(
      app: controller,
      store: MemoryEngineStateStore(),
    );
    addTearDown(engine.dispose);
    final ExitPool pool = ExitPool(
      id: 'pool-a',
      name: 'PoolA',
      nodeIds: <String>['hk1', 'hk2'],
      includeDirect: true,
    );
    engine.setProfile(engine.profile.copyWith(
      pools: <ExitPool>[pool],
      finalPoolId: 'pool-a',
    ));
    engine.setNodes(nodes);

    String? picked;
    tester.view.physicalSize = const Size(780, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: PoolExpansionPanel(
              group: exitGroupForPool(
                pool: pool,
                members: nodes,
                candidates: nodes,
                selectedNodeId: 'hk1',
                ruleCount: 1,
                policiesEnabled: true,
              ),
              nodes: <ExitNode>[
                for (final ProxyNode n in nodes)
                  exitNodeOf(n, sourceName: '手动添加'),
              ],
              isPool: true,
              connected: false,
              controller: controller,
              engine: engine,
              onEditPool: () {},
              onSpeedTestGroup: () {},
              selectionOverrideId: 'hk1',
              onSelectionOverride: (String id) => picked = id,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    // The complete standard pool template, nothing hidden or
    // re-worded: five mode segments + note, edit / speed
    // capsules, enable-policy switch, current-node banner,
    // direct row and per-member exclude buttons.
    for (final String segment in <String>[
      '自动',
      '智能',
      '手动',
      '故障转移',
      '负载均衡',
    ]) {
      expect(find.text(segment), findsOneWidget, reason: segment);
    }
    expect(find.textContaining('测速选最快'), findsOneWidget);
    expect(find.text('编辑出口池'), findsOneWidget);
    expect(find.text('测速本池'), findsOneWidget);
    expect(find.text('启用策略'), findsOneWidget);
    expect(find.text('当前节点'), findsOneWidget);
    expect(find.text('当前指定'), findsNothing);
    expect(find.text('直连 DIRECT'), findsOneWidget);
    expect(find.byTooltip('从本池排除'), findsNWidgets(2));

    await tester.tap(find.text('香港 02').last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(picked, 'hk2');
    // The pool itself is untouched: still auto, no pin.
    final ExitPool after = engine.profile.poolById('pool-a')!;
    expect(after.selectorType, SelectorType.auto);
    expect(after.selectedNodeId, isNull);
  });
}
