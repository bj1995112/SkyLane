/// Unified pool template batch: 首页池 = 代理池 card/panel,
/// 规则指定 = corresponding pool panel (information +
/// operations, no member list; node pick via 编辑出口池）,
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
import 'package:skylane/ui/widgets/proxy_card_standard.dart';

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
    expect(line, contains('下次重试'));
    expect(line, isNot(contains('测速已到期')));
  });

  group('poolTimingLine ledger wording （账本口径）', () {
    final DateTime last = DateTime(2026, 12, 31, 8, 0);
    final DateTime next = DateTime(2026, 12, 31, 8, 15);

    test('one minute before due: 已测 · 下次, never 已到期', () {
      final String line = poolTimingLine(
        lastProbeAt: last,
        nextProbeAt: next,
        connected: true,
        compact: true,
        now: next.subtract(const Duration(minutes: 1)),
      );
      expect(line, '08:00 已测 · 下次 08:15');
      expect(line, isNot(contains('已到期')));
    });

    test('at/after due: 待测速 (connected), not 已到期 forever', () {
      for (final DateTime now in <DateTime>[
        next,
        next.add(const Duration(minutes: 30)),
      ]) {
        final String line = poolTimingLine(
          lastProbeAt: last,
          nextProbeAt: next,
          connected: true,
          compact: true,
          now: now,
        );
        expect(line, '08:00 已测 · 待测速');
        expect(line, isNot(contains('已到期')));
      }
      expect(
        poolTimingLine(
          lastProbeAt: last,
          nextProbeAt: next,
          connected: false,
          compact: true,
          now: next.add(const Duration(minutes: 1)),
        ),
        '08:00 已测 · 连接后测速',
      );
    });

    test('probing wins over due wording: 测速中', () {
      expect(
        poolTimingLine(
          lastProbeAt: last,
          nextProbeAt: next,
          connected: true,
          compact: true,
          probing: true,
          now: next.add(const Duration(minutes: 1)),
        ),
        '08:00 已测 · 测速中',
      );
    });

    test('all-failed: 下次重试 before, 待重试 after', () {
      final DateTime attempt = DateTime(2026, 12, 31, 8, 10);
      final DateTime retry = DateTime(2026, 12, 31, 8, 25);
      expect(
        poolTimingLine(
          lastProbeAt: last,
          nextProbeAt: retry,
          lastAttemptAt: attempt,
          lastAttemptAllFailed: true,
          connected: true,
          compact: true,
          now: attempt.add(const Duration(minutes: 1)),
        ),
        '08:10 已测 · 全部失败 · 下次重试 08:25',
      );
      expect(
        poolTimingLine(
          lastProbeAt: last,
          nextProbeAt: retry,
          lastAttemptAt: attempt,
          lastAttemptAllFailed: true,
          connected: true,
          compact: true,
          now: retry.add(const Duration(minutes: 1)),
        ),
        '08:10 已测 · 全部失败 · 待重试',
      );
    });

    test('after a manual probe the ledger restores 下次 time', () {
      // Manual sweep stamps a fresh last/next in the ledger;
      // the line reads the new 下次 instead of staying 待测速.
      final String line = poolTimingLine(
        lastProbeAt: DateTime(2026, 12, 31, 8, 20),
        nextProbeAt: DateTime(2026, 12, 31, 8, 35),
        connected: true,
        compact: true,
        now: DateTime(2026, 12, 31, 8, 21),
      );
      expect(line, '08:20 已测 · 下次 08:35');
    });

    testWidgets('pools sharing one ledger show identical timing',
        (WidgetTester tester) async {
      // Same ledger snapshot fed to two pool cards (shared
      // member set / shared cadence): identical wording, and
      // not-yet-due never reads 已到期 on either card.
      final String line = poolTimingLine(
        lastProbeAt: last,
        nextProbeAt: next,
        connected: true,
        compact: true,
        now: next.subtract(const Duration(minutes: 1)),
      );
      Widget card(String name) => PoolStandardCard(
            kind: ProxyCardKind.pool,
            id: name,
            fields: PoolCardFields(
              name: name,
              modeLabel: '自动',
              modeColor: Colors.teal,
              badges: const <CardBadge>[CardBadge('自动', Colors.teal)],
              currentLabel: '当前 HK 01',
              metaLine: '3节点 · 健康 3',
              timingLine: line,
              regionCode: 'HK',
              latencyText: '60 ms',
              latencyColor: Colors.green,
            ),
            expanded: true,
            onToggle: () {},
            content: const Text('内容'),
            actions: const Text('操作'),
          );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(children: <Widget>[card('池A'), card('池B')]),
            ),
          ),
        ),
      );
      await tester.pump();
      // Expanded scroll screen shows the full 测速 line on
      // both; expanded-信息 remainder identical too.
      expect(find.textContaining('测速  08:00 已测 · 下次 08:15'), findsNWidgets(2));
      expect(find.text('测速 下次 08:15'), findsNWidgets(2));
      expect(find.textContaining('已到期'), findsNothing);
      expect(tester.takeException(), isNull);
    });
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
      'rule-designated pool panel: information + operations, '
      'no member list, edit entry is the pick path',
      (WidgetTester tester) async {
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

    int editTaps = 0;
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
              onEditPool: () => editTaps++,
              onSpeedTestGroup: () {},
              selectionOverrideId: 'hk1',
              onSelectionOverride: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    // The standard pool panel: five mode segments + note,
    // edit / speed capsules, enable-policy switch and the
    // current-node banner — information + operations only.
    // No member list: no direct row, no exclude buttons, no
    // search / locate, and 香港 02 appears nowhere.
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
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('测速本池'), findsOneWidget);
    expect(find.text('引用本池的规则参与匹配'), findsOneWidget);
    expect(find.text('本池当前节点'), findsOneWidget);
    expect(find.text('当前指定'), findsNothing);
    expect(find.text('直连 DIRECT'), findsNothing);
    expect(find.byTooltip('从本池排除'), findsNothing);
    expect(find.text('香港 02'), findsNothing);
    expect(find.text('搜索池内节点'), findsNothing);
    expect(find.text('定位当前'), findsNothing);
    expect(find.textContaining('成员 2 个 · 健康'), findsOneWidget);
    expect(find.textContaining('实际走向：本机 →'), findsOneWidget);

    // The edit capsule is the one pick path.
    await tester.ensureVisible(find.text('编辑'));
    await tester.tap(find.text('编辑'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(editTaps, 1);
    // The pool itself is untouched: still auto, no pin.
    final ExitPool after = engine.profile.poolById('pool-a')!;
    expect(after.selectorType, SelectorType.auto);
    expect(after.selectedNodeId, isNull);
  });
}
