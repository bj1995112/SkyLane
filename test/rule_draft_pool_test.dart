// Exclusive-pool model v2 （规则专属池）: a rule that selects a
// pool clones that template pool once on first save (named
// after the rule, numeric suffix on collision; membership口径 /
// mode / parameters / pin copied in full, sourceSubscriptionId
// never copied) and binds the clone — generatedByRule +
// originRuleId + originPoolId stamped. The template pool is
// never written by a rule save, and there is no definition
// comparison, no reuse of an equal pool, no orphan cleanup,
// no rename dialog. Afterwards the rule only ever edits its
// own exclusive pool in place (same id): switching mode /
// members / pin never adds a pool. Designating one node is a
// direct pin on the rule and creates no pool; an existing
// exclusive pool stays referenced so switching back binds
// straight back to it. Cancelling discards the draft.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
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

List<ProxyNode> _nodes() => <ProxyNode>[
      _node('hk1', 'HK 01', 'HK'),
      _node('jp1', 'JP 01', 'JP'),
      _node('jp2', 'JP 02', 'JP'),
    ];

Future<EngineController> _pump(
  WidgetTester tester, {
  double width = 390,
  double height = 1200,
  double textScale = 1,
  String language = SkyLanguage.zhHans,
  List<ExitPool> extraPools = const <ExitPool>[],
  SelectorType? fallbackSelector,
}) async {
  final AppController app = AppController();
  app.state.manualNodes.addAll(_nodes());
  final EngineController engine = EngineController(app: app);
  engine.selectPreset('preset-full');
  if (extraPools.isNotEmpty || fallbackSelector != null) {
    engine.applyProfile(engine.profile.copyWith(
      pools: <ExitPool>[
        for (final ExitPool pool in engine.profile.pools)
          pool.id == 'pool-proxy' && fallbackSelector != null
              ? pool.copyWith(selectorType: fallbackSelector)
              : pool,
        ...extraPools,
      ],
    ));
  }
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: SkyL10n(
        language: language,
        child: MediaQuery(
          data: MediaQueryData(
            size: Size(width, height),
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(body: StrategyPage(engine: engine)),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
  return engine;
}

/// Scroll [finder] to the middle of its viewport before tapping
/// it. Plain ensureVisible (alignment 0) only reveals the start
/// edge: the rule editor's 保存 row ended up half-clipped at
/// the sheet's bottom edge and the tap missed it entirely
/// (targeted5: centre y=1152, hit test landed elsewhere), so
/// the save never happened and no dialog/pool followed.
Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.tap(finder);
  // Sheet/dialog animations need a first frame, then the
  // animation duration, then a settle frame.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump();
}


/// Pick a node through 编辑出口池 (the panel lists no
/// members): manual mode in the editor, tap the checked
/// row's explicit 「设为当前」 button to make it 当前选中
/// (click口径统一后点卡只切换勾选，点行会把节点取消勾选、
/// 变成成员编辑，保存时按成员草稿克隆专属池）, save the
/// editor back to the rule draft.
Future<void> _pinViaEditor(WidgetTester tester, String nodeId) async {
  await _tapVisible(tester, find.text('编辑').last);
  await _tapVisible(tester, find.text('手动').last);
  await _tapVisible(tester,
      find.byKey(ValueKey<String>('node-template-set-current-$nodeId')));
  await _tapVisible(tester, find.text('保存').last);
}

/// Remove a member through 编辑出口池: uncheck it in the
/// editor and save back to the rule draft.
Future<void> _uncheckViaEditor(WidgetTester tester, String nodeId) async {
  await _tapVisible(tester, find.text('编辑').last);
  await _tapVisible(
      tester, find.byKey(ValueKey<String>('node-template-check-$nodeId')));
  await _tapVisible(tester, find.text('保存').last);
}

Future<void> _openNewRule(
  WidgetTester tester, {
  bool english = false,
  String name = '我的规则',
  String domain = 'mysite.example.com',
}) async {
  final Finder create = find.text(english ? 'New' : '新建');
  // At 320px + 2x text + English the scene/traffic cards push
  // the rule-table header below the lazy ListView's cache
  // extent, so the button is not even built yet. Drag until it
  // exists, then scroll it into view and tap.
  for (int i = 0; i < 30 && create.evaluate().isEmpty; i++) {
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pump(const Duration(milliseconds: 300));
  }
  expect(create, findsWidgets);
  await _tapVisible(tester, create.first);
  expect(find.text('新建规则'), findsOneWidget);
  await tester.ensureVisible(find.widgetWithText(TextField, '例如 游戏平台'));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.enterText(find.widgetWithText(TextField, '例如 游戏平台'), name);
  await tester.ensureVisible(find.widgetWithText(TextField, 'example.com'));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.enterText(find.widgetWithText(TextField, 'example.com'), domain);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _openPoolPanel(WidgetTester tester) async {
  // Panel-open marker: the rule editor's pool panel key (the
  // 编辑 capsule also exists on pool cards behind the sheet,
  // and the panel's old edit-entry note 选/换节点、增减成员…
  // was removed in the scroll-card copy pass, so neither text
  // can prove the panel is open). Language-independent.
  Finder panelFinder() => find.byWidgetPredicate((Widget w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith('rule-pool-panel-'));
  bool panelOpen() => panelFinder().evaluate().isNotEmpty;
  // A manual-mode pool starts with the panel already open.
  if (panelOpen()) return;
  // The switch row may be below the sheet's lazy build extent.
  for (int i = 0; i < 10 && find.text('改池模式 / 选节点').evaluate().isEmpty; i++) {
    await tester.drag(
        find.byType(SingleChildScrollView).last, const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 300));
    if (panelOpen()) return;
  }
  final Finder label = find.text('改池模式 / 选节点');
  final Finder toggle = find.descendant(
    of: find.ancestor(of: label, matching: find.byType(Row)),
    matching: find.byType(Switch),
  );
  for (int attempt = 0; attempt < 3; attempt++) {
    await Scrollable.ensureVisible(tester.element(label.first), alignment: 0.5);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(toggle);
    await tester.pump(const Duration(milliseconds: 500));
    // Panel really open (its edit-entry note); a tap
    // swallowed by the still-animating sheet at
    // 320px/2x/EN retries instead of failing later with a
    // misleading No element.
    if (panelOpen()) return;
  }
  expect(panelFinder(), findsWidgets);
}

Future<void> _saveRule(WidgetTester tester, {bool english = false}) async {
  await _tapVisible(tester, find.text(english ? 'Save' : '保存').last);
  // The editor sheet must be gone: saving never opens a rename
  // dialog, so a still-open editor means the tap missed (or a
  // validation error, which the retry then surfaces as-is).
  for (int attempt = 0;
      attempt < 2 &&
          (find.text('新建规则').evaluate().isNotEmpty ||
              find.text('规则详情').evaluate().isNotEmpty);
      attempt++) {
    await _tapVisible(tester, find.text(english ? 'Save' : '保存').last);
  }
  expect(find.text('新建规则'), findsNothing);
  expect(find.text('规则详情'), findsNothing);
  // No interception dialog ever appears.
  expect(
      find.byKey(const ValueKey<String>('rule-draft-pool-name')), findsNothing);
  expect(find.byKey(const ValueKey<String>('rule-draft-save-as-new')),
      findsNothing);
}

/// Open an existing rule by name from the rule table search.
Future<void> _openExistingRule(WidgetTester tester, String name) async {
  for (int i = 0; i < 8 && find.text('搜索规则').evaluate().isEmpty; i++) {
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pump(const Duration(milliseconds: 300));
  }
  await tester.enterText(find.byType(TextField).first, name);
  await tester.pump(const Duration(milliseconds: 300));
  // Card may already be expanded from a previous open.
  final Finder ruleActions = find.byWidgetPredicate((Widget w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith('policy-edit-'));
  if (ruleActions.evaluate().isEmpty) {
    await _tapVisible(tester, find.text(name).last);
  }
  await _tapVisible(tester, ruleActions.last);
  expect(find.text('规则详情'), findsOneWidget);
}

/// From the open rule editor (pool panel open): pick the JP
/// region in the pool editor, return to the rule editor, and
/// save the rule (auto-save generates the new pool directly).
Future<void> _pickRegionAndSave(WidgetTester tester,
    {bool english = false}) async {
  await _tapVisible(tester, find.text('编辑').last);
  // 筛选条件默认收纳，先展开再点地区芯片。
  await _tapVisible(
      tester, find.byKey(const ValueKey<String>('node-template-filter-toggle')));
  await _tapVisible(tester, find.textContaining('日本 JP · 2').first);
  // The pool editor's own save returns to the rule editor draft.
  await _tapVisible(tester, find.text('保存').last);
  expect(find.byKey(const ValueKey<String>('pool-editor-name')), findsNothing);
  expect(find.text('3 走哪个出口池'), findsOneWidget);
  await _saveRule(tester, english: english);
}

FlowPolicy _rule(EngineController engine, String name) =>
    engine.profile.policies.firstWhere((p) => p.name == name);

ExitPool _ownPool(EngineController engine, String ruleName) {
  final FlowPolicy rule = _rule(engine, ruleName);
  final ExitPool pool = engine.profile.poolById(rule.poolId)!;
  expect(pool.generatedByRule, isTrue, reason: ruleName);
  expect(pool.originRuleId, rule.id, reason: ruleName);
  return pool;
}

/// Tap a pool-mode segment （自动/智能/手动/故障转移/负载均衡） in
/// the open panel and let the draft snack bar expire.
Future<void> _tapMode(WidgetTester tester, String segment) async {
  await _tapVisible(tester, find.text(segment).first);
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  group('auto name / clone identity helpers', () {
    test('pool name is the rule name, suffix past duplicate/built-in', () {
      expect(
        autoRulePoolName(
          ruleName: '我的规则',
          existingNames: const <String>['Proxy', 'AI池'],
        ),
        '我的规则',
      );
      expect(
        autoRulePoolName(
          ruleName: '我的规则',
          existingNames: const <String>['我的规则'],
        ),
        '我的规则 2',
      );
      expect(
        autoRulePoolName(
          ruleName: 'Proxy',
          existingNames: const <String>['Proxy'],
        ),
        'Proxy 2',
      );
    });

    test('clone copies membership/mode/params/pin, not subscription', () {
      final ExitPool template = ExitPool(
        id: 'pool-tpl',
        name: '模板',
        nodeIds: const <String>['hk1'],
        regionFilter: const <String>['JP'],
        excludedNodeIds: const <String>['jp2'],
        sourceSubscriptionIds: const <String>['sub-1'],
        protocolFilter: const <String>['ss'],
        nameKeywords: const <String>['pro'],
        nameExcludeKeywords: const <String>['trial'],
        excludeMultiplierAbove: 2,
        includeAll: false,
        includeDirect: true,
        selectorType: SelectorType.manual,
        selectedNodeId: 'jp1',
        sourceSubscriptionId: 'sub-1',
        urltestUrl: 'https://example.com/generate_204',
      );
      final ExitPool clone = exitPoolWithNewIdentity(
        template,
        id: 'pool-own',
        name: '规则',
        originRuleId: 'pol-1',
      );
      expect(clone.id, 'pool-own');
      expect(clone.nodeIds, <String>['hk1']);
      expect(clone.regionFilter, <String>['JP']);
      expect(clone.excludedNodeIds, <String>['jp2']);
      expect(clone.sourceSubscriptionIds, <String>['sub-1']);
      expect(clone.protocolFilter, <String>['ss']);
      expect(clone.nameKeywords, <String>['pro']);
      expect(clone.nameExcludeKeywords, <String>['trial']);
      expect(clone.excludeMultiplierAbove, 2);
      expect(clone.includeDirect, isTrue);
      expect(clone.selectorType, SelectorType.manual);
      expect(clone.selectedNodeId, 'jp1');
      expect(clone.urltestUrl, 'https://example.com/generate_204');
      expect(clone.sourceSubscriptionId, isNull);
      expect(clone.generatedByRule, isTrue);
      expect(clone.originRuleId, 'pol-1');
      expect(clone.originPoolId, isNull);
      expect(poolIsRuleExclusive(clone), isTrue);
      expect(poolIsRuleExclusive(template), isFalse);
      expect(poolIsExclusiveForRule(clone, 'pol-1'), isTrue);
      expect(poolIsExclusiveForRule(clone, 'pol-2'), isFalse);
    });
  });

  testWidgets('new dedicated exit starts all-nodes auto, no template clone',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(tester);
    final int poolCount = engine.profile.pools.length;
    await _openNewRule(tester);
    expect(find.text('3 走哪个出口池'), findsOneWidget);
    expect(find.textContaining('只影响这条规则'), findsOneWidget);
    // No comparison / reuse / orphan-cleanup wording anywhere.
    expect(find.textContaining('复用'), findsNothing);
    expect(find.textContaining('孤儿'), findsNothing);
    await _saveRule(tester);

    expect(engine.profile.pools.length, poolCount + 1);
    final ExitPool own = _ownPool(engine, '我的规则');
    expect(own.id, isNot('pool-proxy'));
    expect(own.name, '我的规则');
    expect(own.originPoolId, isNull);
    expect(own.includeAll, isTrue);
    expect(own.selectorType, SelectorType.auto);
    final ExitPool proxy = engine.profile.poolById('pool-proxy')!;
    expect(proxy.generatedByRule, isFalse);
    expect(proxy.originRuleId, isNull);
    expect(proxy.selectorType, SelectorType.auto);
    expect(proxy.selectedNodeId, isNull);
    final FlowPolicy created = _rule(engine, '我的规则');
    expect(created.poolId, own.id);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('shared exit hides dedicated pools until switch on',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(tester);
    await _openNewRule(tester);
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    await _openNewRule(tester, name: '第二条', domain: 'second.example.com');
    await _tapVisible(tester, find.text('共用出口').last);
    await _tapVisible(tester, find.textContaining('兜底池 · 0条规则在用').last);
    expect(find.textContaining('我的规则（专属 ·'), findsNothing);
    expect(find.text('AI池'), findsNothing);
    await _tapVisible(tester, find.textContaining('兜底池 · 0条规则在用').last);
    await _tapVisible(
        tester, find.byKey(const ValueKey<String>('show-dedicated-pools')));
    await _tapVisible(tester, find.textContaining('兜底池 · 0条规则在用').last);
    expect(find.textContaining('我的规则（专属 · 1条规则在用 · 选后改共用）'), findsOneWidget);
    await _tapVisible(
        tester, find.textContaining('我的规则（专属 · 1条规则在用 · 选后改共用）').last);
    await _saveRule(tester);
    final FlowPolicy created = _rule(engine, '第二条');
    expect(created.sharedExit, isTrue);
    final ExitPool pool = engine.profile.poolById(created.poolId)!;
    expect(pool.isDedicatedPool, isFalse);
    expect(_rule(engine, '我的规则').sharedExit, isTrue);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('pinning one node is direct, no pool created',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(tester);
    final int poolCount = engine.profile.pools.length;
    await _openNewRule(tester);
    await _openPoolPanel(tester);
    await _pinViaEditor(tester, 'jp1');
    await _saveRule(tester);

    expect(engine.profile.pools.length, poolCount);
    final ExitPool proxy = engine.profile.poolById('pool-proxy')!;
    expect(proxy.selectorType, SelectorType.auto);
    expect(proxy.selectedNodeId, isNull);
    expect(proxy.includeAll, isTrue);
    final FlowPolicy created = _rule(engine, '我的规则');
    expect(created.hasDirectPin, isTrue);
    expect(created.selectedNodeId, 'jp1');
    expect(created.selectorType, SelectorType.manual);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'repeated mode switches update the exclusive pool in place, '
      'pool count and pin retained', (WidgetTester tester) async {
    final EngineController engine = await _pump(tester);
    // Fallback mode must not leak into the new dedicated exit.
    engine.applyProfile(engine.profile.copyWith(pools: <ExitPool>[
      for (final ExitPool pool in engine.profile.pools)
        pool.id == 'pool-proxy'
            ? pool.copyWith(
                selectorType: SelectorType.smart, selectedNodeId: 'jp1')
            : pool,
    ]));
    await tester.pump(const Duration(milliseconds: 400));
    await _openNewRule(tester);
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    final ExitPool own = _ownPool(engine, '我的规则');
    final int poolCount = engine.profile.pools.length;
    expect(own.selectorType, SelectorType.auto);
    final String? pin = own.selectedNodeId;
    expect(pin, isNull);

    // Failover last: once the pool runs failover the editor's
    // behaviour is 故障转移 and the panel switch hides (the
    // behaviour dropdown is the way back), so repeated panel
    // switches run auto/smart first.
    for (final (String, SelectorType) step in <(String, SelectorType)>[
      ('自动', SelectorType.auto),
      ('智能', SelectorType.smart),
      ('自动', SelectorType.auto),
      ('故障转移', SelectorType.failover),
    ]) {
      await _openExistingRule(tester, '我的规则');
      await _openPoolPanel(tester);
      await _tapMode(tester, step.$1);
      await _saveRule(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(engine.profile.pools.length, poolCount, reason: step.$1);
      final ExitPool after = _ownPool(engine, '我的规则');
      expect(after.id, own.id, reason: step.$1);
      expect(after.selectorType, step.$2, reason: step.$1);
      expect(after.selectedNodeId, pin, reason: '${step.$1} pin retained');
      // Template pool never written by rule saves.
      expect(engine.profile.poolById('pool-proxy')!.selectorType,
          SelectorType.smart);
      expect(engine.profile.poolById('pool-proxy')!.selectedNodeId, 'jp1');
    }
  });

  testWidgets('member edit updates the exclusive pool in place, same id',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(tester);
    await _openNewRule(tester);
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    final ExitPool own = _ownPool(engine, '我的规则');
    final int poolCount = engine.profile.pools.length;

    await _openExistingRule(tester, '我的规则');
    await _openPoolPanel(tester);
    await _uncheckViaEditor(tester, 'hk1');
    // Draft only until the rule saves.
    expect(engine.profile.poolById(own.id)!.excludedNodeIds, isEmpty);
    await tester.pump(const Duration(seconds: 5));
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));

    expect(engine.profile.pools.length, poolCount);
    final ExitPool after = _ownPool(engine, '我的规则');
    expect(after.id, own.id);
    // Removed through the editor: hk1 is simply not a
    // member of the saved definition any more.
    expect(after.nodeIds.toSet(), <String>{'jp1', 'jp2'});
    expect(after.excludedNodeIds, isEmpty);
    expect(engine.profile.poolById('pool-proxy')!.excludedNodeIds, isEmpty);
  });

  testWidgets('two dedicated exits with different modes stay independent',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(tester);
    final int poolCount = engine.profile.pools.length;
    Future<void> makeRule(String name, String domain, String segment) async {
      await _openNewRule(tester, name: name, domain: domain);
      await _openPoolPanel(tester);
      await _tapMode(tester, segment);
      await _saveRule(tester);
      await tester.pump(const Duration(seconds: 5));
    }

    await makeRule('规则A', 'a.example.com', '智能');
    await makeRule('规则B', 'b.example.com', '故障转移');

    expect(engine.profile.pools.length, poolCount + 2);
    expect(
        engine.profile.poolById('pool-proxy')!.selectorType, SelectorType.auto);
    final ExitPool a = _ownPool(engine, '规则A');
    final ExitPool b = _ownPool(engine, '规则B');
    expect(a.id, isNot(b.id));
    expect(a.selectorType, SelectorType.smart);
    expect(b.selectorType, SelectorType.failover);
    expect(a.originPoolId, isNull);
    expect(b.originPoolId, isNull);

    // Editing A's mode leaves B and the template alone.
    await _openExistingRule(tester, '规则A');
    await _openPoolPanel(tester);
    await _tapMode(tester, '自动');
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(engine.profile.pools.length, poolCount + 2);
    expect(_ownPool(engine, '规则A').id, a.id);
    expect(_ownPool(engine, '规则A').selectorType, SelectorType.auto);
    expect(_ownPool(engine, '规则B').selectorType, SelectorType.failover);
  });

  testWidgets('single-node pin switched to pool mode creates dedicated once',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(tester);
    final int poolCount = engine.profile.pools.length;
    await _openNewRule(tester);
    await _openPoolPanel(tester);
    await _pinViaEditor(tester, 'jp1');
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(engine.profile.pools.length, poolCount);
    expect(_rule(engine, '我的规则').hasDirectPin, isTrue);

    await _openExistingRule(tester, '我的规则');
    await _openPoolPanel(tester);
    await _tapMode(tester, '自动');
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(engine.profile.pools.length, poolCount + 1);
    final ExitPool own = _ownPool(engine, '我的规则');
    expect(own.originPoolId, isNull);
    expect(_rule(engine, '我的规则').hasDirectPin, isFalse);

    // Switching mode again reuses the same exclusive pool.
    await _openExistingRule(tester, '我的规则');
    await _openPoolPanel(tester);
    await _tapMode(tester, '智能');
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(engine.profile.pools.length, poolCount + 1);
    expect(_ownPool(engine, '我的规则').id, own.id);
    expect(_ownPool(engine, '我的规则').selectorType, SelectorType.smart);
  });

  testWidgets(
      'bound pool -> pin -> back to pool mode rebinds the same '
      'exclusive pool, never a new one', (WidgetTester tester) async {
    final EngineController engine = await _pump(tester);
    await _openNewRule(tester);
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    final ExitPool own = _ownPool(engine, '我的规则');
    final int poolCount = engine.profile.pools.length;

    await _openExistingRule(tester, '我的规则');
    await _openPoolPanel(tester);
    await _pinViaEditor(tester, 'jp1');
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(engine.profile.pools.length, poolCount);
    final FlowPolicy pinned = _rule(engine, '我的规则');
    expect(pinned.hasDirectPin, isTrue);
    expect(pinned.poolId, own.id);
    expect(pinned.selectedNodeId, 'jp1');
    // Exclusive pool retained and still referenced for switch-back.
    expect(engine.profile.poolById(own.id), isNotNull);

    await _openExistingRule(tester, '我的规则');
    await _openPoolPanel(tester);
    await _tapMode(tester, '智能');
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(engine.profile.pools.length, poolCount);
    final ExitPool after = _ownPool(engine, '我的规则');
    expect(after.id, own.id);
    expect(after.selectorType, SelectorType.smart);
    expect(_rule(engine, '我的规则').hasDirectPin, isFalse);
  });

  testWidgets('cancelling the rule edit discards the draft',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(tester);
    await _openNewRule(tester);
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    final ExitPool own = _ownPool(engine, '我的规则');
    final int poolCount = engine.profile.pools.length;

    await _openExistingRule(tester, '我的规则');
    await _openPoolPanel(tester);
    await _tapMode(tester, '智能');
    await _uncheckViaEditor(tester, 'hk1');
    await tester.pump(const Duration(seconds: 5));
    await _tapVisible(tester, find.text('取消').last);
    // Unsaved-changes confirm, if shown, discards.
    if (find.text('放弃修改').evaluate().isNotEmpty) {
      await _tapVisible(tester, find.text('放弃修改').last);
    }
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('规则详情'), findsNothing);
    expect(engine.profile.pools.length, poolCount);
    final ExitPool after = engine.profile.poolById(own.id)!;
    expect(after.selectorType, SelectorType.auto);
    expect(after.excludedNodeIds, isEmpty);
  });

  testWidgets('renaming the rule renames its exclusive pool on save',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(tester);
    await _openNewRule(tester);
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));
    final ExitPool own = _ownPool(engine, '我的规则');
    expect(own.name, '我的规则');
    final int poolCount = engine.profile.pools.length;

    await _openExistingRule(tester, '我的规则');
    await tester.ensureVisible(find.widgetWithText(TextField, '例如 游戏平台'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.widgetWithText(TextField, '例如 游戏平台'), '改名后的规则');
    await tester.pump(const Duration(milliseconds: 300));
    await _saveRule(tester);
    await tester.pump(const Duration(seconds: 5));

    expect(engine.profile.pools.length, poolCount);
    final ExitPool after = _ownPool(engine, '改名后的规则');
    expect(after.id, own.id);
    expect(after.name, '改名后的规则');
  });

  testWidgets('EN + 320px + 2x text: clone-on-save stays usable',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      width: 320,
      height: 1200,
      textScale: 2,
      language: SkyLanguage.english,
    );
    final int poolCount = engine.profile.pools.length;
    await _openNewRule(tester, english: true);
    await _openPoolPanel(tester);
    await _pickRegionAndSave(tester, english: true);
    expect(tester.takeException(), isNull);
    expect(engine.profile.pools.length, poolCount + 1);
    final ExitPool own = _ownPool(engine, '我的规则');
    expect(own.name, '我的规则');
    expect(own.regionFilter, <String>['JP']);
    expect(engine.profile.poolById('pool-proxy')!.includeAll, isTrue);
    expect(engine.profile.poolById('pool-proxy')!.regionFilter, isEmpty);
    await tester.pump(const Duration(seconds: 5));
  });
}
