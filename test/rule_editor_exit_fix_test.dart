// Rule-editor exit fixes:
// - the panel 启用策略 switch and the editor 启用 switch are one
//   truth, scoped to this rule (never "any bound rule");
// - initialisation follows the current bound exit, never a
//   residual exclusive pool, and never silently switches;
// - a single-node save preserves the bound pool reference and
//   any member draft (exclusive pool in place, or cloned once);
// - renaming a built-in-template / rule pool in pool editing
//   copies: original rule + pool stay, a same-name rule and its
//   exclusive pool are added; no rename edits in place;
// - pool editing preserves customName / showOnHome.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/strategy_page.dart';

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

ExitPool _proxy() =>
    ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true);

ExitPool _shared() => ExitPool(
      id: 'shared-pool',
      name: '共用池',
      nodeIds: const <String>['hk1', 'jp1', 'jp2'],
      selectorType: SelectorType.smart,
    );

ExitPool _residualOwn() => ExitPool(
      id: 'own-a',
      name: '残留专属',
      nodeIds: const <String>['hk1'],
      selectorType: SelectorType.failover,
      originRuleId: 'rule-a',
      originPoolId: 'shared-pool',
      generatedByRule: true,
      showOnHome: false,
      customName: true,
    );

FlowPolicy _rule(
  String id,
  String name, {
  String? poolId,
  bool enabled = true,
  bool shared = false,
  String? pin,
}) =>
    FlowPolicy(
      id: id,
      name: name,
      flowClass: FlowClass(
        id: 'class-$id',
        name: name,
        domainSuffixes: <String>['$id.example.com'],
      ),
      poolId: poolId,
      selectorType: pin == null ? SelectorType.auto : SelectorType.manual,
      selectedNodeId: pin,
      enabled: enabled,
      sharedExit: shared,
    );

Future<EngineController> _pump(
  WidgetTester tester, {
  required List<FlowPolicy> policies,
  required List<ExitPool> pools,
  String subPage = '总览',
}) async {
  final AppController app = AppController();
  app.state.manualNodes.addAll(<ProxyNode>[
    _node('hk1', 'HK 01', 'HK'),
    _node('jp1', 'JP 01', 'JP'),
    _node('jp2', 'JP 02', 'JP'),
  ]);
  final EngineController engine = EngineController(app: app);
  engine.selectPreset('preset-full');
  engine.applyProfile(engine.profile.copyWith(
    policies: policies,
    pools: pools,
    ruleSets: const <RuleSetRef>[],
    finalPoolId: 'pool-proxy',
    finalDirect: false,
    preservedBuiltinPools: const <String, ExitPool>{},
    preservedScenePools: const <String, ExitPool>{},
  ));
  tester.view.physicalSize = const Size(390, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: StrategyPage(engine: engine, initialSubPage: subPage),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
  return engine;
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.tap(finder);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump();
}



/// Remove a member through 编辑出口池: uncheck it in the
/// editor and save back to the rule draft.
Future<void> _uncheckViaEditor(WidgetTester tester, String nodeId) async {
  await _tapVisible(tester, find.text('编辑').last);
  await _tapVisible(
      tester, find.byKey(ValueKey<String>('node-template-check-$nodeId')));
  await _tapVisible(tester, find.text('保存').last);
}

Future<void> _openRule(WidgetTester tester, String name) async {
  for (int i = 0; i < 10 && find.text('搜索规则').evaluate().isEmpty; i++) {
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pump(const Duration(milliseconds: 300));
  }
  await tester.enterText(find.byType(TextField).first, name);
  await tester.pump(const Duration(milliseconds: 300));
  final Finder ruleActions = find.byWidgetPredicate((Widget w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith('policy-edit-'));
  if (ruleActions.evaluate().isEmpty) {
    await _tapVisible(tester, find.text(name).last);
  }
  await _tapVisible(tester, ruleActions.last);
  expect(find.text('规则详情'), findsOneWidget);
}

Future<void> _openPanel(WidgetTester tester) async {
  // 流式卡定版后规则卡的「编辑」常驻右侧列，编辑器
  // 抽屉打开时也能找到，不能再拿它当面板已开的
  // 标志；面板开没开看面板自己的启用策略开关。
  if (find
      .byKey(const ValueKey<String>('pool-panel-policies-enabled'))
      .evaluate()
      .isNotEmpty) {
    return;
  }
  final Finder label = find.text('改池模式 / 选节点');
  await _tapVisible(
    tester,
    find.descendant(
      of: find.ancestor(of: label, matching: find.byType(Row)),
      matching: find.byType(Switch),
    ),
  );
  expect(find.byKey(const ValueKey<String>('pool-panel-policies-enabled')),
      findsOneWidget);
}

Future<void> _saveRule(WidgetTester tester) async {
  await _tapVisible(tester, find.text('保存').last);
  expect(find.text('规则详情'), findsNothing);
  await tester.pump(const Duration(seconds: 5));
}

bool _switchValue(WidgetTester tester, Finder finder) =>
    tester.widget<Switch>(finder).value;

Finder _bottomEnabledSwitch() => find.descendant(
      of: find.ancestor(of: find.text('启用'), matching: find.byType(Row)),
      matching: find.byType(Switch),
    );

FlowPolicy _policy(EngineController engine, String id) =>
    engine.profile.policies.firstWhere((FlowPolicy p) => p.id == id);

void main() {
  testWidgets(
      'shared bound exit wins over residual own pool; '
      'double enable switches are one truth for this rule',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[
        _rule('rule-a', '规则A',
            poolId: 'shared-pool', enabled: false, shared: true),
        _rule('rule-b', '规则B', poolId: 'shared-pool', shared: true),
      ],
      pools: <ExitPool>[_proxy(), _shared(), _residualOwn()],
    );
    final int poolCount = engine.profile.pools.length;

    await _openRule(tester, '规则A');
    // Current bound exit is the shared pool, not 残留专属.
    expect(find.textContaining('共用池 · 2条规则在用'), findsOneWidget);
    await _openPanel(tester);
    expect(find.text('JP 02'), findsNothing);
    expect(find.textContaining('选/换节点、增减成员、排除节点都点'),
        findsOneWidget);
    final Finder panelSwitch =
        find.byKey(const ValueKey<String>('pool-panel-policies-enabled'));
    await Scrollable.ensureVisible(tester.element(panelSwitch), alignment: 0.5);
    await tester.pump(const Duration(milliseconds: 300));
    // This rule is disabled even though rule B (same pool) is on.
    expect(_switchValue(tester, panelSwitch), isFalse);

    await _tapVisible(tester, panelSwitch);
    await Scrollable.ensureVisible(tester.element(_bottomEnabledSwitch().first),
        alignment: 0.5);
    await tester.pump(const Duration(milliseconds: 300));
    expect(_switchValue(tester, _bottomEnabledSwitch().first), isTrue);

    await _tapVisible(tester, _bottomEnabledSwitch().first);
    await Scrollable.ensureVisible(tester.element(panelSwitch), alignment: 0.5);
    await tester.pump(const Duration(milliseconds: 300));
    expect(_switchValue(tester, panelSwitch), isFalse);

    await _saveRule(tester);
    expect(_policy(engine, 'rule-a').enabled, isFalse);
    expect(_policy(engine, 'rule-b').enabled, isTrue);
    expect(_policy(engine, 'rule-a').poolId, 'shared-pool');
    expect(_policy(engine, 'rule-a').sharedExit, isTrue);
    expect(engine.profile.pools.length, poolCount);
    final ExitPool residual = engine.profile.poolById('own-a')!;
    expect(residual.name, '残留专属');
    expect(residual.nodeIds, <String>['hk1']);
    expect(residual.selectorType, SelectorType.failover);
  });

  testWidgets('pure single-node pin preserves bound shared reference',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[
        _rule('rule-a', '规则A', poolId: 'shared-pool', shared: true, pin: 'jp1'),
      ],
      pools: <ExitPool>[_proxy(), _shared(), _residualOwn()],
    );
    final int poolCount = engine.profile.pools.length;

    await _openRule(tester, '规则A');
    expect(find.text('JP 02'), findsNothing);
    expect(find.textContaining('选/换节点、增减成员、排除节点都点'),
        findsOneWidget);
    await _saveRule(tester);

    final FlowPolicy saved = _policy(engine, 'rule-a');
    expect(saved.hasDirectPin, isTrue);
    expect(saved.directNodeId, 'jp1');
    expect(saved.poolId, 'shared-pool');
    // Model invariant: a direct pin's poolId is retention only,
    // so sharedExit itself stays false.
    expect(saved.sharedExit, isFalse);
    expect(engine.profile.pools.length, poolCount);
    expect(engine.profile.poolById('own-a')!.nodeIds, <String>['hk1']);
    expect(engine.profile.poolById('shared-pool')!.excludedNodeIds, isEmpty);
  });

  testWidgets(
      'single-node member draft is cloned into an exclusive '
      'holder; shared pool untouched', (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[
        _rule('rule-a', '规则A', poolId: 'shared-pool', shared: true, pin: 'jp1'),
      ],
      pools: <ExitPool>[_proxy(), _shared()],
    );
    final int poolCount = engine.profile.pools.length;

    await _openRule(tester, '规则A');
    await _uncheckViaEditor(tester, 'hk1');
    await tester.pump(const Duration(seconds: 5));
    // Draft only until save.
    expect(engine.profile.poolById('shared-pool')!.excludedNodeIds, isEmpty);
    await _saveRule(tester);

    final FlowPolicy saved = _policy(engine, 'rule-a');
    expect(saved.hasDirectPin, isTrue);
    expect(saved.directNodeId, 'jp1');
    expect(saved.poolId, isNotNull);
    expect(saved.poolId, isNot('shared-pool'));
    expect(engine.profile.pools.length, poolCount + 1);
    final ExitPool holder = engine.profile.poolById(saved.poolId)!;
    expect(holder.isDedicatedPool, isTrue);
    expect(holder.originRuleId, 'rule-a');
    expect(holder.originPoolId, 'shared-pool');
    // hk1 removed through the editor: not a member of the
    // saved definition.
    expect(holder.nodeIds.toSet(), <String>{'jp1', 'jp2'});
    expect(holder.excludedNodeIds, isEmpty);
    expect(holder.selectorType, SelectorType.smart);
    expect(engine.profile.poolById('shared-pool')!.excludedNodeIds, isEmpty);
  });

  testWidgets(
      'single-node member draft updates residual exclusive '
      'pool in place and references it', (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[
        _rule('rule-a', '规则A', poolId: 'shared-pool', shared: true, pin: 'jp1'),
      ],
      pools: <ExitPool>[_proxy(), _shared(), _residualOwn()],
    );
    final int poolCount = engine.profile.pools.length;

    await _openRule(tester, '规则A');
    await _uncheckViaEditor(tester, 'hk1');
    await tester.pump(const Duration(seconds: 5));
    await _saveRule(tester);

    final FlowPolicy saved = _policy(engine, 'rule-a');
    expect(saved.directNodeId, 'jp1');
    expect(saved.poolId, 'own-a');
    expect(engine.profile.pools.length, poolCount);
    final ExitPool own = engine.profile.poolById('own-a')!;
    expect(own.nodeIds.toSet(), <String>{'jp1', 'jp2'});
    expect(own.excludedNodeIds, isEmpty);
    expect(own.selectorType, SelectorType.smart);
    expect(own.customName, isTrue);
    expect(own.showOnHome, isFalse);
    expect(engine.profile.poolById('shared-pool')!.excludedNodeIds, isEmpty);
  });

  testWidgets('dangling bound exit is shown and preserved, not swapped',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[
        _rule('rule-a', '规则A', poolId: 'missing-pool', shared: true),
      ],
      pools: <ExitPool>[_proxy(), _shared()],
    );
    final int poolCount = engine.profile.pools.length;

    await _openRule(tester, '规则A');
    expect(
      find.text('原绑定出口已失效；不改出口保存会保留原绑定，不会静默换池。'),
      findsOneWidget,
    );
    await _saveRule(tester);

    expect(_policy(engine, 'rule-a').poolId, 'missing-pool');
    expect(engine.profile.pools.length, poolCount);
  });

  testWidgets(
      'renaming a template-sourced rule pool copies: same-name '
      'rule + exclusive pool added, original untouched',
      (WidgetTester tester) async {
    final ExitPool own = ExitPool(
      id: 'own-a',
      name: '原专属',
      nodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.smart,
      originRuleId: 'rule-a',
      originPoolId: 'pool-ai',
      generatedByRule: true,
      showOnHome: false,
      sourceTemplateId: 'preset-full',
      customName: true,
    );
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[_rule('rule-a', '原规则', poolId: 'own-a')],
      pools: <ExitPool>[_proxy(), own],
      subPage: '出口池',
    );
    final int poolCount = engine.profile.pools.length;
    final int ruleCount = engine.profile.policies.length;

    await _tapVisible(tester, find.text('原专属').first);
    await _tapVisible(tester, find.text('编辑').last);
    await tester.enterText(
      find.byKey(const ValueKey<String>('pool-editor-name')),
      '新规则池',
    );
    await tester.pump(const Duration(milliseconds: 300));
    await _tapVisible(tester, find.text('保存').last);
    await tester.pump(const Duration(seconds: 5));

    expect(engine.profile.pools.length, poolCount + 1);
    expect(engine.profile.policies.length, ruleCount + 1);
    final ExitPool original = engine.profile.poolById('own-a')!;
    expect(original.name, '原专属');
    expect(original.nodeIds, <String>['hk1', 'jp1']);
    expect(original.customName, isTrue);
    expect(original.showOnHome, isFalse);
    expect(original.sourceTemplateId, 'preset-full');
    expect(_policy(engine, 'rule-a').name, '原规则');
    expect(_policy(engine, 'rule-a').poolId, 'own-a');

    final FlowPolicy copiedRule =
        engine.profile.policies.firstWhere((p) => p.name == '新规则池');
    expect(copiedRule.id, isNot('rule-a'));
    expect(copiedRule.flowClass.domainSuffixes, <String>['rule-a.example.com']);
    final ExitPool copiedPool = engine.profile.poolById(copiedRule.poolId)!;
    expect(copiedPool.name, '新规则池');
    expect(copiedPool.id, isNot('own-a'));
    expect(copiedPool.isDedicatedPool, isTrue);
    expect(copiedPool.originRuleId, copiedRule.id);
    expect(copiedPool.originPoolId, 'own-a');
    expect(copiedPool.nodeIds, <String>['hk1', 'jp1']);
    expect(copiedPool.selectorType, SelectorType.smart);
    expect(copiedPool.customName, isTrue);
    expect(copiedPool.showOnHome, isFalse);
  });

  testWidgets(
      'pool edit without rename is in place and preserves '
      'customName / showOnHome', (WidgetTester tester) async {
    final ExitPool own = ExitPool(
      id: 'own-a',
      name: '原专属',
      nodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.smart,
      originRuleId: 'rule-a',
      generatedByRule: true,
      showOnHome: false,
      sourceTemplateId: 'preset-full',
      customName: true,
    );
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[_rule('rule-a', '原规则', poolId: 'own-a')],
      pools: <ExitPool>[_proxy(), own],
      subPage: '出口池',
    );
    final int poolCount = engine.profile.pools.length;
    final int ruleCount = engine.profile.policies.length;

    await _tapVisible(tester, find.text('原专属').first);
    await _tapVisible(tester, find.text('编辑').last);
    await _tapVisible(tester, find.text('保存').last);
    await tester.pump(const Duration(seconds: 5));

    expect(engine.profile.pools.length, poolCount);
    expect(engine.profile.policies.length, ruleCount);
    final ExitPool saved = engine.profile.poolById('own-a')!;
    expect(saved.name, '原专属');
    expect(saved.customName, isTrue);
    expect(saved.showOnHome, isFalse);
  });

  testWidgets('renaming an ordinary shared pool stays in place',
      (WidgetTester tester) async {
    final ExitPool shared = _shared().copyWith(
      showOnHome: false,
      customName: true,
    );
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[
        _rule('rule-a', '规则A', poolId: 'shared-pool', shared: true),
      ],
      pools: <ExitPool>[_proxy(), shared],
      subPage: '出口池',
    );
    final int poolCount = engine.profile.pools.length;
    final int ruleCount = engine.profile.policies.length;

    await _tapVisible(tester, find.text('共用池').first);
    await _tapVisible(tester, find.text('编辑').last);
    await tester.enterText(
      find.byKey(const ValueKey<String>('pool-editor-name')),
      '共用新池',
    );
    await tester.pump(const Duration(milliseconds: 300));
    await _tapVisible(tester, find.text('保存').last);
    await tester.pump(const Duration(seconds: 5));

    expect(engine.profile.pools.length, poolCount);
    expect(engine.profile.policies.length, ruleCount);
    final ExitPool saved = engine.profile.poolById('shared-pool')!;
    expect(saved.name, '共用新池');
    expect(saved.customName, isTrue);
    expect(saved.showOnHome, isFalse);
    expect(_policy(engine, 'rule-a').poolId, 'shared-pool');
  });
}
