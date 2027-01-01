// Widget test (simple group model): editing a flow policy,
// opening the bound pool's panel and picking one node is a
// direct pin on the policy — no new pool, the shared pool
// itself is not rewritten.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/widgets/pool_expansion_panel.dart';

ProxyNode _node(String id, String name, String region) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.shadowsocks,
      server: '$id.example.com',
      port: 8388,
      password: 'pw',
      method: 'aes-256-gcm',
      region: region,
    );

Future<EngineController> _pumpStrategy(
  WidgetTester tester,
  List<ProxyNode> nodes,
) async {
  final AppController app = AppController();
  app.state.manualNodes.addAll(nodes);
  final EngineController engine = EngineController(app: app);
  // Default scene is minimal (no AI policy); this editor test
  // exercises the full-template wiring.
  engine.selectPreset('preset-full');
  tester.view.physicalSize = const Size(780, 1688);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: StrategyPage(engine: engine, initialSubPage: '流策略')),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
  // Rule table search locates the row in the merged overview.
  for (int i = 0; i < 8 && find.text('搜索规则').evaluate().isEmpty; i++) {
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pump(const Duration(milliseconds: 300));
  }
  await tester.enterText(find.byType(TextField).first, 'AI 服务');
  await tester.pump(const Duration(milliseconds: 300));
  // Rule cards are collapsed by default (one line of 走向）:
  // tap expands, then 编辑规则 in the ⋯ menu opens the
  // unified editor — there is no separate 编辑条件 entry.
  await tester.ensureVisible(find.text('AI 服务').last);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.text('AI 服务').last);
  await tester.pump(const Duration(milliseconds: 400));
  expect(find.text('编辑条件'), findsNothing);
  expect(find.text('编辑规则'), findsNothing);
  final Finder ruleActions = find.byWidgetPredicate((Widget w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('policy-actions-') &&
          !(w.key! as ValueKey<String>)
              .value
              .startsWith('policy-actions-row-'));
  await tester.ensureVisible(ruleActions.last);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(ruleActions.last);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 700));
  await tester.tap(find.text('编辑规则').last);
  await tester.pump(const Duration(milliseconds: 600));
  expect(find.text('规则详情'), findsOneWidget);
  // The ⋯ menu's edit entry opens the unified editor.
  expect(find.text('1 匹配什么'), findsOneWidget);
  expect(find.text('2 怎么处置'), findsOneWidget);
  return engine;
}

void main() {
  testWidgets('manual selector shows pool nodes and saves the pick',
      (WidgetTester tester) async {
    final EngineController engine = await _pumpStrategy(
      tester,
      <ProxyNode>[_node('hk1', 'HK 01', 'HK'), _node('jp1', 'JP 01', 'JP')],
    );
    final int poolCountBefore = engine.profile.pools.length;

    // Panel off = save with the selected pool: a stock rule
    // with no exclusive pool yet clones the template pool on
    // save (pool mode stated, no per-rule mode layer); the old
    // automatic periodic-probing sentence is deleted.
    expect(find.text('3 走哪个出口池'), findsOneWidget);
    expect(find.textContaining('只影响这条规则'), findsOneWidget);
    expect(find.textContaining('故障转移、负载均衡都在池模式里选'), findsOneWidget);
    expect(find.textContaining('自动：定期测速'), findsNothing);
    expect(find.text('HK 01'), findsNothing);

    await tester.ensureVisible(find.text('选节点 / 改池模式'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.descendant(
        of: find.ancestor(
            of: find.text('选节点 / 改池模式'), matching: find.byType(Row)),
        matching: find.byType(Switch)));
    await tester.pump(const Duration(milliseconds: 400));

    // The corresponding pool's standard panel, complete and
    // unchanged: mode segments, edit capsule, enable-policy
    // switch and the current-node banner (effective first
    // member HK 01) with the shared ◎ 定位当前 button.
    expect(find.byType(PoolExpansionPanel), findsOneWidget);
    expect(find.text('编辑出口池'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PoolExpansionPanel),
        matching: find.text('启用策略'),
      ),
      findsOneWidget,
    );
    for (final String segment in <String>['故障转移', '负载均衡']) {
      expect(find.text(segment), findsWidgets, reason: segment);
    }
    // Rule editor shows only the global state sentence; the
    // switch itself lives in settings / pool panel.
    expect(find.textContaining('全局手动故障切换：'), findsNothing);
    expect(find.text('本池当前节点'), findsOneWidget);
    expect(find.text('定位当前'), findsOneWidget);
    expect(find.text('HK 01'), findsWidgets); // banner (+ row below fold)

    await tester.ensureVisible(find.text('JP 01'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('JP 01'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 600));

    // Direct pin: stored on the policy only; the bound pool
    // (and the catch-all) keep their mode/members and no pool
    // was created.
    final FlowPolicy ai =
        engine.profile.policies.firstWhere((p) => p.id == 'policy-ai');
    expect(ai.hasDirectPin, isTrue);
    expect(ai.directNodeId, 'jp1');
    expect(ai.selectorType, SelectorType.manual);
    expect(ai.selectedNodeId, 'jp1');
    for (final String poolId in <String>[kAiPoolId, kFallbackPoolId]) {
      // AI template is a stashed clone source; fallback is live.
      final ExitPool pool = engine.profile.poolOrPreservedById(poolId)!;
      expect(pool.selectorType, SelectorType.auto, reason: poolId);
      expect(pool.selectedNodeId, isNull, reason: poolId);
    }
    expect(engine.profile.pools, hasLength(poolCountBefore));

    final Map<String, dynamic> config =
        compileConfig(engine.profile, engine.nodes);
    // Pool outbounds stay auto (urltest); the pinned policy
    // routes straight to the node's outbound — simple group
    // model: no per-rule selector group （旧 Proxy·手动·jp1
    // 标签已不存在）.
    final List<dynamic> outbounds = config['outbounds'] as List;
    final Map<dynamic, dynamic> poolOutbound =
        outbounds.firstWhere((o) => (o as Map)['tag'] == '兜底池') as Map;
    expect(poolOutbound['type'], 'urltest');
    expect(
      outbounds.where((o) => '${(o as Map)['tag']}'.contains('手动')),
      isEmpty,
    );
    final List<dynamic> rules =
        (config['route'] as Map<dynamic, dynamic>)['rules'] as List;
    expect(
      rules.where((r) => (r as Map)['outbound'] == 'JP 01'),
      isNotEmpty,
      reason: 'AI 规则直达 JP 01 节点 outbound',
    );
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('manual selector with no nodes shows an empty state',
      (WidgetTester tester) async {
    await _pumpStrategy(tester, const <ProxyNode>[]);
    await tester.ensureVisible(find.text('选节点 / 改池模式'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.descendant(
        of: find.ancestor(
            of: find.text('选节点 / 改池模式'), matching: find.byType(Row)),
        matching: find.byType(Switch)));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('池内暂无节点'), findsOneWidget);
  });

  testWidgets('pool editor prefills name and explicit membership',
      (WidgetTester tester) async {
    final AppController app = AppController();
    app.state.manualNodes.addAll(<ProxyNode>[
      _node('jp1', 'JP 01', 'JP'),
      _node('jp2', 'JP 02', 'JP'),
      _node('hk1', 'HK 01', 'HK'),
    ]);
    final EngineController engine = EngineController(app: app);
    // Default scene is minimal (no AI policy); this editor test
    // exercises the full-template wiring.
    engine.selectPreset('preset-full');
    // Imported strategy-group style pool: explicit nodeIds, no
    // region filter. Editing must prefill the name and must not
    // present it as 全部.
    engine.applyProfile(fullProfile().copyWith(
      pools: <ExitPool>[
        ...fullProfile().pools,
        ExitPool(id: 'pool-jp', name: '日本', nodeIds: <String>['jp1', 'jp2']),
      ],
    ));
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home:
            Scaffold(body: StrategyPage(engine: engine, initialSubPage: '出口池')),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    // Pool card shows reference count.
    expect(find.textContaining('共用 · 0条'), findsWidgets);
    final Finder jpCard = find.text('日本').first;
    // Purpose pools push the appended 日本 card below the fold.
    await tester.scrollUntilVisible(jpCard, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 300));
    // Expand the 日本 pool by tapping its card, then open the editor.
    await tester.ensureVisible(jpCard);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(jpCard);
    await tester.pump(const Duration(milliseconds: 400));
    // Bottom-bar edit on the 日本 card itself (every pool card
    // carries one now, folded and expanded).
    final Finder edit = find.descendant(
      of: find.byKey(const ValueKey<String>('strategy-pool-pool-jp')),
      matching: find.text('编辑出口池'),
    );
    await tester.scrollUntilVisible(edit, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(edit);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('编辑出口池'), findsWidgets);
    // Several search fields now carry controllers too, so identify
    // the editor name field by its stable key instead of by being
    // the first controlled TextField in tree order.
    final TextField nameField = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('pool-editor-name')),
    );
    expect(nameField.controller!.text, '日本');
    // Dynamic region chips carry live counts; explicit members are
    // reported as preserved instead of a fake 全部 selection.
    expect(find.textContaining('日本 JP · 2'), findsOneWidget);
    expect(find.textContaining('含 2 个指定节点'), findsOneWidget);
    // Multi-select an extra region and save: membership unions.
    await tester.ensureVisible(find.textContaining('香港 HK · 1'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.textContaining('香港 HK · 1'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 600));
    final ExitPool pool = engine.profile.poolById('pool-jp')!;
    expect(pool.name, '日本');
    expect(pool.includeAll, isFalse);
    expect(pool.regionFilter, <String>['HK']);
    expect(pool.nodeIds, <String>['jp1', 'jp2']);
    expect(engine.poolMembers(pool).length, 3);
  });

  test('excluded nodes leave membership and compiled config', () {
    final AppController app = AppController();
    app.state.manualNodes.addAll(<ProxyNode>[
      _node('hk1', 'HK 01', 'HK'),
      _node('jp1', 'JP 01', 'JP'),
    ]);
    final EngineController engine = EngineController(app: app);
    // Default scene is minimal (no AI policy); this editor test
    // exercises the full-template wiring.
    engine.selectPreset('preset-full');
    engine.setPoolNodeExcluded('pool-proxy', 'hk1', true);
    final ExitPool pool = engine.profile.poolById('pool-proxy')!;
    expect(engine.poolMembers(pool).map((n) => n.id), <String>['jp1']);
    expect(engine.poolCandidates(pool).length, 2);
    final Map<String, dynamic> config =
        compileConfig(engine.profile, engine.nodes);
    final Map<dynamic, dynamic> poolOutbound = (config['outbounds'] as List)
        .firstWhere((o) => (o as Map)['tag'] == '兜底池') as Map;
    expect(poolOutbound['outbounds'], <String>['JP 01']);
    // JSON round-trip keeps the exclusion (backward compatible).
    final ExitPool restored = ExitPool.fromJson(pool.toJson());
    expect(restored.excludedNodeIds, <String>['hk1']);
    engine.setPoolNodeExcluded('pool-proxy', 'hk1', false);
    expect(
        engine.poolMembers(engine.profile.poolById('pool-proxy')!).length, 2);
  });

  testWidgets('single edit button opens the unified editor',
      (WidgetTester tester) async {
    await _pumpStrategy(tester, const <ProxyNode>[]);
  });

  testWidgets('new rule: name, conditions, exit and placement in one sheet',
      (WidgetTester tester) async {
    final AppController app = AppController();
    app.state.manualNodes.add(_node('jp1', 'JP 01', 'JP'));
    final EngineController engine = EngineController(app: app);
    engine.selectPreset('preset-full');
    tester.view.physicalSize = const Size(780, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: StrategyPage(engine: engine)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    for (int i = 0; i < 10 && find.text('新建').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.ensureVisible(find.text('新建'));
    await tester.tap(find.text('新建'));
    await tester.pump(const Duration(milliseconds: 600));

    // One sheet: placement choice, conditions (copy optional), exit.
    expect(find.text('新建规则'), findsOneWidget);
    expect(find.text('放在哪里'), findsOneWidget);
    expect(find.text('规则表最前'), findsOneWidget);
    expect(find.text('国内直连之前'), findsOneWidget);
    expect(find.text('国内直连之后'), findsOneWidget);
    expect(find.text('末尾（兜底之前）'), findsOneWidget);
    expect(find.text('1 匹配什么'), findsOneWidget);
    expect(find.text('只复制条件（不复制出口）'), findsOneWidget);
    expect(find.text('2 怎么处置'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '例如 游戏平台'), '我的规则');
    await tester.enterText(
        find.widgetWithText(TextField, 'example.com'), 'mysite.example.com');
    await tester.tap(find.text('国内直连之后'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 600));

    final List<FlowPolicy> policies = engine.profile.policies;
    final int cn = policies.indexWhere((p) => p.id == 'policy-cn');
    final FlowPolicy created = policies.firstWhere((p) => p.name == '我的规则');
    expect(policies.indexOf(created), cn + 1);
    expect(created.flowClass.domainSuffixes, <String>['mysite.example.com']);
    expect(created.enabled, isTrue);
    await tester.pump(const Duration(seconds: 1));
  });
}
