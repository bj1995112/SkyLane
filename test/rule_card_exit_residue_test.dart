// Rule-card shape + exit-attribute residue cleanup:
// - collapsed summary is 匹配计数+首项 + 出口 (never the
//   full condition wall); expanded fields span the full
//   card width with the full match detail; 编辑 (the
//   only operation) is the bottom primary action, no
//   更多 menu, no 编辑条件 entry;
// - changing the exit attribute in the editor （专属 → 共用 /
//   固定单节点 / 直连） drops the old binding and auto-cleans
//   the old dedicated pool, unless it is the default exit or
//   other wiring still references it (kept + labelled);
// - an untouched save keeps the residual dedicated pool;
// - models pruneDedicatedPoolResidue + isDefaultExitPool and
//   engine updatePolicy abandon paths follow the same rule,
//   while a bare node pin keeps its retained pool reference.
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
      nodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.smart,
    );

ExitPool _own({String id = 'own-a', String name = '规则A'}) => ExitPool(
      id: id,
      name: name,
      nodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.auto,
      originRuleId: 'rule-a',
      originPoolId: 'shared-pool',
      generatedByRule: true,
    );

FlowPolicy _rule({
  String? poolId = 'own-a',
  bool shared = false,
  String? pin,
  String? fallbackPoolId,
  List<String> domainSuffixes = const <String>['a.example.com'],
}) =>
    FlowPolicy(
      id: 'rule-a',
      name: '规则A',
      flowClass: FlowClass(
        id: 'class-a',
        name: '规则A',
        domainSuffixes: domainSuffixes,
      ),
      poolId: poolId,
      selectorType: pin == null ? SelectorType.auto : SelectorType.manual,
      selectedNodeId: pin,
      sharedExit: shared,
      fallbackPoolId: fallbackPoolId,
    );

Future<EngineController> _pump(
  WidgetTester tester, {
  required List<FlowPolicy> policies,
  required List<ExitPool> pools,
  String? finalPoolId = 'pool-proxy',
}) async {
  final AppController app = AppController();
  app.state.manualNodes.addAll(<ProxyNode>[
    _node('hk1', 'HK 01', 'HK'),
    _node('jp1', 'JP 01', 'JP'),
  ]);
  final EngineController engine = EngineController(app: app);
  engine.selectPreset('preset-full');
  engine.applyProfile(engine.profile.copyWith(
    policies: policies,
    pools: pools,
    ruleSets: const <RuleSetRef>[],
    finalPoolId: finalPoolId,
    finalDirect: false,
    preservedBuiltinPools: const <String, ExitPool>{},
    preservedScenePools: const <String, ExitPool>{},
  ));
  tester.view.physicalSize = const Size(390, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: StrategyPage(engine: engine)),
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

Future<void> _openRule(WidgetTester tester) async {
  for (int i = 0; i < 10 && find.text('搜索规则').evaluate().isEmpty; i++) {
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pump(const Duration(milliseconds: 300));
  }
  await tester.enterText(find.byType(TextField).first, '规则A');
  await tester.pump(const Duration(milliseconds: 300));
  final Finder ruleActions = find.byWidgetPredicate((Widget w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith('policy-edit-'));
  if (ruleActions.evaluate().isEmpty) {
    await _tapVisible(tester, find.text('规则A').last);
  }
  await _tapVisible(tester, ruleActions.last);
  expect(find.text('规则详情'), findsOneWidget);
}

Future<void> _saveRule(WidgetTester tester) async {
  await _tapVisible(tester, find.text('保存').last);
  expect(find.text('规则详情'), findsNothing);
  await tester.pump(const Duration(seconds: 5));
}

FlowPolicy _policy(EngineController engine) =>
    engine.profile.policies.firstWhere((FlowPolicy p) => p.id == 'rule-a');

void main() {
  group('models pruneDedicatedPoolResidue / isDefaultExitPool', () {
    RoutingProfile profile({
      required FlowPolicy policy,
      List<FlowPolicy> others = const <FlowPolicy>[],
      String? finalPoolId = 'pool-proxy',
      Map<String, PolicyPoolBinding> preserved =
          const <String, PolicyPoolBinding>{},
    }) =>
        RoutingProfile(
          id: 'p',
          name: 'p',
          policies: <FlowPolicy>[policy, ...others],
          pools: <ExitPool>[_proxy(), _shared(), _own()],
          finalPoolId: finalPoolId,
          preservedPolicyBindings: preserved,
        );

    test('unreferenced old dedicated pool is removed, binding cleared', () {
      final RoutingProfile out = pruneDedicatedPoolResidue(
        profile(policy: _rule(poolId: 'own-a', pin: 'hk1')),
        'rule-a',
      );
      expect(out.poolById('own-a'), isNull);
      expect(out.policies.single.poolId, isNull);
      expect(out.policies.single.directNodeId, 'hk1');
      expect(out.poolById('shared-pool'), isNotNull);
    });

    test('current dedicated exit and keepPoolId holder survive', () {
      final RoutingProfile current = profile(policy: _rule());
      expect(
        pruneDedicatedPoolResidue(current, 'rule-a').poolById('own-a'),
        isNotNull,
      );
      final RoutingProfile holder =
          profile(policy: _rule(poolId: 'own-a', pin: 'hk1'));
      expect(
        pruneDedicatedPoolResidue(holder, 'rule-a', keepPoolId: 'own-a')
            .poolById('own-a'),
        isNotNull,
      );
    });

    test('default exit / fallback / other rule / stash references keep it', () {
      final FlowPolicy pin = _rule(poolId: null, pin: 'hk1');
      expect(
        pruneDedicatedPoolResidue(
          profile(policy: pin, finalPoolId: 'own-a'),
          'rule-a',
        ).poolById('own-a'),
        isNotNull,
        reason: 'default exit',
      );
      expect(
        pruneDedicatedPoolResidue(
          profile(
              policy: _rule(poolId: null, pin: 'hk1', fallbackPoolId: 'own-a')),
          'rule-a',
        ).poolById('own-a'),
        isNotNull,
        reason: 'own fallback',
      );
      final FlowPolicy other = FlowPolicy(
        id: 'rule-b',
        name: '规则B',
        flowClass: FlowClass(id: 'class-b', name: '规则B'),
        poolId: 'own-a',
        sharedExit: true,
      );
      expect(
        pruneDedicatedPoolResidue(
          profile(policy: pin, others: <FlowPolicy>[other]),
          'rule-a',
        ).poolById('own-a'),
        isNotNull,
        reason: 'another rule binds it',
      );
      expect(
        pruneDedicatedPoolResidue(
          profile(
            policy: pin,
            preserved: <String, PolicyPoolBinding>{
              'x': PolicyPoolBinding(poolId: 'own-a'),
            },
          ),
          'rule-a',
        ).poolById('own-a'),
        isNotNull,
        reason: 'stashed wiring',
      );
    });

    test('isDefaultExitPool follows finalDirect', () {
      final RoutingProfile p = profile(policy: _rule(), finalPoolId: 'own-a');
      expect(p.isDefaultExitPool('own-a'), isTrue);
      expect(p.isDefaultExitPool('shared-pool'), isFalse);
      expect(p.isDefaultExitPool(null), isFalse);
      expect(
        p.copyWith(finalDirect: true).isDefaultExitPool('own-a'),
        isFalse,
      );
    });
  });

  group('engine updatePolicy residue', () {
    Future<EngineController> engineFor(WidgetTester tester) => _pump(
          tester,
          policies: <FlowPolicy>[_rule()],
          pools: <ExitPool>[_proxy(), _shared(), _own()],
        );

    testWidgets('clearPoolId auto-cleans the old dedicated pool',
        (WidgetTester tester) async {
      final EngineController engine = await engineFor(tester);
      engine.updatePolicy('rule-a', clearPoolId: true);
      expect(_policy(engine).poolId, isNull);
      expect(engine.profile.poolById('own-a'), isNull);
    });

    testWidgets('switching to direct drops exit wiring and old pool',
        (WidgetTester tester) async {
      final EngineController engine = await engineFor(tester);
      engine.updatePolicy(
        'rule-a',
        action: const FlowAction.direct(),
      );
      final FlowPolicy saved = _policy(engine);
      expect(saved.action.type, FlowActionType.direct);
      expect(saved.poolId, isNull);
      expect(saved.sharedExit, isFalse);
      expect(saved.hasDirectPin, isFalse);
      expect(engine.profile.poolById('own-a'), isNull);
    });

    testWidgets('bare node pin keeps the retained pool reference',
        (WidgetTester tester) async {
      final EngineController engine = await engineFor(tester);
      engine.updatePolicy('rule-a', selectedNodeId: 'hk1');
      expect(_policy(engine).directNodeId, 'hk1');
      expect(_policy(engine).poolId, 'own-a');
      expect(engine.profile.poolById('own-a'), isNotNull);
    });
  });

  testWidgets(
      'collapsed card badge row under name with fallback '
      'label; expanded fields full width, 编辑 slot '
      'primary with no 更多 menu', (WidgetTester tester) async {
    await _pump(
      tester,
      policies: <FlowPolicy>[_rule()],
      pools: <ExitPool>[_proxy(), _shared(), _own()],
      finalPoolId: 'own-a',
    );
    for (int i = 0; i < 10 && find.text('搜索规则').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.enterText(find.byType(TextField).first, '规则A');
    await tester.pump(const Duration(milliseconds: 300));

    // 折叠露 2 行：匹配 + 出口（富文本行，出口含当前）。
    final Finder route = find.textContaining('出口  专属池', findRichText: true);
    expect(route, findsOneWidget);
    // Badges fixed under the name; route below them, same-name
    // pool deduped to 专属池, fallback carried by 兜底 badge.
    final double nameBottom = tester.getBottomLeft(find.text('规则A').last).dy;
    expect(find.text('兜底'), findsWidgets);
    expect(find.text('代理'), findsWidgets);
    expect(find.text('专属'), findsWidgets);
    expect(tester.getTopLeft(find.text('兜底').last).dy,
        greaterThanOrEqualTo(nameBottom - 1));
    expect(tester.getTopLeft(route).dy,
        greaterThan(tester.getBottomLeft(find.text('兜底').last).dy - 1));
    // 唯一操作走槽位：折叠态就能看到编辑（只文字），没有更多。
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('编辑条件'), findsNothing);
    // 规则字段归属：行为在属性行，折叠信息行说
    // 匹配+出口；单项条件就写这一项。
    expect(find.textContaining('匹配  后缀 a.example.com', findRichText: true),
        findsOneWidget);

    await _tapVisible(tester, find.text('规则A').last);
    final Finder fields =
        find.byKey(const ValueKey<String>('policy-fields-rule-a'));
    expect(fields, findsOneWidget);
    // Full card width (390 page - page padding - card insets),
    // far wider than the header text squeezed beside controls.
    expect(tester.getSize(fields).width, greaterThan(300));
    // 状态只说一次：开关在右侧，展开字段不再重复「状态」。
    expect(find.text('状态'), findsNothing);
    expect(find.text('匹配'), findsOneWidget);
    expect(find.text('出口'), findsOneWidget);
    expect(find.text('当前'), findsOneWidget);
    expect(find.text('专属池'), findsWidgets);
    expect(find.text('兜底'), findsWidgets);
    expect(find.text('专属'), findsWidgets);
    expect(find.text('编辑条件'), findsNothing);
    // 展开后编辑仍是槽位主操作（不沉底），不进更多；
    // 本卡没有更多按钮（场景卡的更多不在本卡内）。
    final Finder editItem =
        find.byKey(const ValueKey<String>('policy-edit-rule-a'));
    expect(editItem, findsOneWidget);
    expect(find.text('编辑'), findsOneWidget);
    expect(tester.getSize(editItem).height, 32);
    expect(
      find.descendant(
        of: find.ancestor(
            of: editItem,
            matching: find.byKey(const ValueKey<String>('rule-a'))),
        matching: find.text('更多'),
      ),
      findsNothing,
    );
    await _tapVisible(tester, editItem);
    expect(find.text('规则详情'), findsOneWidget);
  });

  testWidgets(
      'bottom row right-to-left: 编辑, drag, main switch '
      'same row; immediate drag (no long-press)', (tester) async {
    await _pump(
      tester,
      policies: <FlowPolicy>[_rule()],
      pools: <ExitPool>[_proxy(), _shared(), _own()],
      finalPoolId: 'own-a',
    );
    final Finder switchFinder =
        find.byKey(const ValueKey<String>('policy-switch-rule-a'));
    final Finder dragFinder =
        find.byKey(const ValueKey<String>('policy-drag-rule-a'));
    await tester.scrollUntilVisible(switchFinder, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(switchFinder);
    await tester.pump(const Duration(milliseconds: 300));
    expect(switchFinder, findsOneWidget);
    expect(dragFinder, findsOneWidget);
    // 三区下区：编辑只文字参与下区横排不藏更多。
    final Finder moreFinder =
        find.byKey(const ValueKey<String>('policy-edit-rule-a'));
    expect(moreFinder, findsOneWidget);
    expect(find.byKey(const ValueKey<String>('sky-card-action-bar')),
        findsWidgets);
    final Offset switchC = tester.getCenter(switchFinder);
    final Offset dragC = tester.getCenter(dragFinder);
    final Offset moreC = tester.getCenter(moreFinder);
    // 三区下区同一行、按序列主开关→拖拽→主操作
    // 从右往左填（本卡无更多）：主开关最右，拖拽
    // 在其左，编辑再左，三者同行不重叠、不再排
    // 右侧开关列上下堆。
    expect(dragC.dy, closeTo(switchC.dy, 2));
    expect(moreC.dy, closeTo(switchC.dy, 2));
    expect(tester.getRect(moreFinder).right,
        lessThanOrEqualTo(tester.getRect(dragFinder).left + 0.5),
        reason: '编辑 left of drag in bottom row');
    expect(tester.getRect(dragFinder).right,
        lessThanOrEqualTo(tester.getRect(switchFinder).left + 0.5),
        reason: 'drag left of main switch in bottom row');
    expect(switchC.dx, greaterThan(dragC.dx));
    expect(dragC.dx, greaterThan(moreC.dx));
    // Original handle style + immediate drag listener only.
    expect(
      find.descendant(
          of: dragFinder, matching: find.byIcon(Icons.drag_indicator)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: dragFinder,
        matching: find.byType(ReorderableDragStartListener),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: dragFinder,
        matching: find.byType(ReorderableDelayedDragStartListener),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'folded match line wraps full detail in full-width '
      'scroll screen; expanded shows the full detail', (tester) async {
    final List<String> suffixes = <String>[
      for (int i = 0; i < 14; i++) 's$i.example.com',
    ];
    await _pump(
      tester,
      policies: <FlowPolicy>[_rule(domainSuffixes: suffixes)],
      pools: <ExitPool>[_proxy(), _shared(), _own()],
      finalPoolId: 'own-a',
    );
    for (int i = 0; i < 10 && find.text('搜索规则').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.enterText(find.byType(TextField).first, '规则A');
    await tester.pump(const Duration(milliseconds: 300));
    // 三区中区滚动屏整宽：折叠匹配行带全量明细、
    // 长行换行全文不省略（计数摘要不再出现）；
    // 出口行同屏其后。
    final Finder matchLine = find.textContaining(
        '匹配  后缀 s0.example.com、s1.example.com',
        findRichText: true);
    expect(matchLine, findsOneWidget);
    final RichText matchText = tester.widget<RichText>(matchLine);
    expect(matchText.maxLines, isNull);
    expect(matchText.overflow, isNot(TextOverflow.ellipsis));
    expect(matchText.text.toPlainText(), contains('s13.example.com'));
    // 整宽换行：行宽占满滚动屏内宽（只扣屏内边距），
    // 高度超过单行，证明是换行全文而非单行裁切。
    final Rect screen = tester.getRect(
        find.byKey(const ValueKey<String>('scroll-info-screen')).first);
    expect(tester.getSize(matchLine).width,
        greaterThanOrEqualTo(screen.width - 32));
    expect(tester.getSize(matchLine).height, greaterThan(40));
    expect(find.textContaining('等 14 项'), findsNothing);
    // 展开：滚动屏全显（匹配行仍在）+ 全量明细整宽换行。
    await _tapVisible(tester, find.text('规则A').last);
    expect(matchLine, findsOneWidget);
    final Finder fields =
        find.byKey(const ValueKey<String>('policy-fields-rule-a'));
    expect(
        find.descendant(
            of: fields,
            matching: find.textContaining('后缀 s0.example.com、s1.example.com')),
        findsOneWidget);
    expect(
        find.descendant(
            of: fields, matching: find.textContaining('s13.example.com')),
        findsOneWidget);
  });

  testWidgets('editor 专属 → 共用 auto-cleans the old dedicated pool',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[_rule()],
      pools: <ExitPool>[_proxy(), _shared(), _own()],
    );
    await _openRule(tester);
    await _tapVisible(tester, find.text('共用出口').last);
    expect(find.textContaining('旧专属池自动清理'), findsOneWidget);
    await _saveRule(tester);
    final FlowPolicy saved = _policy(engine);
    expect(saved.sharedExit, isTrue);
    expect(saved.poolId, isNot('own-a'));
    expect(engine.profile.poolById('own-a'), isNull);
    expect(engine.profile.poolById(saved.poolId), isNotNull);
  });

  testWidgets('editor 专属 → 固定单节点 drops binding and old pool',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[_rule()],
      pools: <ExitPool>[_proxy(), _shared(), _own()],
    );
    await _openRule(tester);
    await _tapVisible(tester, find.text('固定单节点').last);
    expect(find.textContaining('旧专属池自动清理'), findsOneWidget);
    await _saveRule(tester);
    final FlowPolicy saved = _policy(engine);
    expect(saved.hasDirectPin, isTrue);
    expect(saved.poolId, isNull);
    expect(saved.sharedExit, isFalse);
    expect(engine.profile.poolById('own-a'), isNull);
  });

  testWidgets('editor 代理 → 直连 drops binding, fallback and old pool',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[_rule(fallbackPoolId: 'shared-pool')],
      pools: <ExitPool>[_proxy(), _shared(), _own()],
    );
    await _openRule(tester);
    await _tapVisible(tester, find.text('直连').last);
    expect(find.textContaining('清掉原出口绑定'), findsOneWidget);
    await _saveRule(tester);
    final FlowPolicy saved = _policy(engine);
    expect(saved.action.type, FlowActionType.direct);
    expect(saved.poolId, isNull);
    expect(saved.sharedExit, isFalse);
    expect(saved.fallbackPoolId, isNull);
    expect(saved.fallbackDirect, isFalse);
    expect(engine.profile.poolById('own-a'), isNull);
  });

  testWidgets(
      'old dedicated pool that is the default exit is kept '
      'and labelled, not cleaned', (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[_rule()],
      pools: <ExitPool>[_proxy(), _shared(), _own()],
      finalPoolId: 'own-a',
    );
    await _openRule(tester);
    // Dedicated exit itself is labelled as the default exit.
    expect(find.textContaining('所选是默认出口'), findsOneWidget);
    await _tapVisible(tester, find.text('共用出口').last);
    expect(find.textContaining('是默认出口'), findsWidgets);
    expect(find.textContaining('保留不删'), findsOneWidget);
    await _saveRule(tester);
    expect(_policy(engine).sharedExit, isTrue);
    expect(engine.profile.poolById('own-a'), isNotNull);
    expect(engine.profile.finalPoolId, 'own-a');
    expect(engine.profile.isDefaultExitPool('own-a'), isTrue);
  });

  testWidgets('untouched save keeps the residual dedicated pool',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      policies: <FlowPolicy>[_rule(poolId: 'shared-pool', shared: true)],
      pools: <ExitPool>[_proxy(), _shared(), _own(name: '残留专属')],
    );
    await _openRule(tester);
    await _saveRule(tester);
    expect(_policy(engine).poolId, 'shared-pool');
    expect(engine.profile.poolById('own-a'), isNotNull);
  });
}
