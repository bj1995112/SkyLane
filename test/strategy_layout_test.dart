// Strategy page two layouts （页签 default / 一页滚动； the
// retired grid value migrates to tabs), foldable scene/flow
// cards, strategy theme scope, and persistence. Rule table
// body itself stays unchanged.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart' show FlowActionType, FlowPolicy;
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/strategy_layout.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/widgets/card_style_picker.dart';
import 'package:skylane/ui/widgets/card_system.dart';

void main() {
  test('layout defaults to tabs, round-trips, grid migrates to tabs', () {
    final StoredState fresh = StoredState();
    expect(fresh.strategyLayout, StrategyLayout.tabs);
    expect(fresh.strategySceneCollapsed, isTrue);
    expect(fresh.strategyFlowCollapsed, isTrue);
    expect(fresh.toJson().containsKey('strategyLayout'), isFalse);

    final StoredState scroll = StoredState(
      strategyLayout: StrategyLayout.scroll,
      strategySceneCollapsed: false,
      strategyFlowCollapsed: false,
    );
    final StoredState restored = StoredState.fromJson(scroll.toJson());
    expect(restored.strategyLayout, StrategyLayout.scroll);
    expect(restored.strategySceneCollapsed, isFalse);
    expect(restored.strategyFlowCollapsed, isFalse);

    // 存量宫格值迁移到页签（默认），不白屏不丢其他状态。
    final Map<String, dynamic> legacy = scroll.toJson()
      ..['strategyLayout'] = 'grid';
    expect(StoredState.fromJson(legacy).strategyLayout, StrategyLayout.tabs);
    expect(StrategyLayout.values, hasLength(2));
    expect(StrategyLayout.tabs.label, '页签');
    expect(StrategyLayout.scroll.label, '一页滚动');
    expect(StrategyLayout.fromName('scroll'), StrategyLayout.scroll);
    expect(StrategyLayout.fromName('grid'), StrategyLayout.tabs);
    expect(StrategyLayout.fromName('bogus'), StrategyLayout.tabs);
    expect(StrategyLayout.fromName(null), StrategyLayout.tabs);
  });

  test('strategy theme scope resolves, previews and resets', () {
    expect(CardKind.of(scope: CardStyleScope.strategy), CardKind.strategy);
    expect(
      CardKind.of(scope: CardStyleScope.strategy, slotId: 'strategy.scene'),
      CardKind.strategyScene,
    );
    expect(
      CardKind.of(scope: CardStyleScope.strategy, slotId: 'strategy.flow'),
      CardKind.strategyFlow,
    );
    expect(
      CardKind.of(scope: CardStyleScope.strategy, slotId: 'strategy.content'),
      CardKind.strategyContent,
    );
    expect(CardKind.strategy.previewKinds, <CardKind>[
      CardKind.strategyScene,
      CardKind.strategyFlow,
      CardKind.strategyContent,
    ]);
    expect(CardKind.strategyScene.fields, isEmpty);
    expect(CardKind.strategyFlow.fields, isEmpty);
    expect(CardKind.strategyContent.fields, isEmpty);

    CardStyleConfig config = CardStyleConfig.factory.withPatch(
      const CardStylePatch(appearance: CardAppearance.deepSeaNight),
      scope: CardStyleScope.strategy,
    );
    config = config.withPatch(
      const CardStylePatch(appearance: CardAppearance.sakura),
      slotId: 'strategy.scene',
    );
    expect(config.resolve(scope: CardStyleScope.strategy).appearance,
        CardAppearance.deepSeaNight);
    expect(
        config
            .resolve(scope: CardStyleScope.strategy, slotId: 'strategy.scene')
            .appearance,
        CardAppearance.sakura);
    expect(
        config
            .resolve(scope: CardStyleScope.strategy, slotId: 'strategy.flow')
            .appearance,
        CardAppearance.deepSeaNight);
    // 内容区 own slot: restyling flow must not sync content
    // (real-device report: the two cards shared strategy.flow).
    config = config.withPatch(
      const CardStylePatch(appearance: CardAppearance.mint),
      slotId: 'strategy.flow',
    );
    expect(
        config
            .resolve(scope: CardStyleScope.strategy, slotId: 'strategy.content')
            .appearance,
        CardAppearance.deepSeaNight);
    expect(
        config
            .resolve(scope: CardStyleScope.strategy, slotId: 'strategy.flow')
            .appearance,
        CardAppearance.mint);
    // Rule cards keep the rules scope, untouched by strategy.
    expect(config.resolve(scope: CardStyleScope.rules).appearance,
        CardAppearance.creamGradient);

    final CardStyleConfig roundTrip = CardStyleConfig.fromJson(config.toJson());
    expect(roundTrip.scopes.keys, contains(CardStyleScope.strategy));
    expect(
        roundTrip
            .resetLayer(scope: CardStyleScope.strategy)
            .resolve(scope: CardStyleScope.strategy)
            .appearance,
        CardAppearance.creamGradient);
  });

  testWidgets(
      'tabs default and one-page scroll keep every entry; '
      'expanded scene bottom row sinks below content',
      (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(780, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: StrategyPage(engine: engine, controller: app)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    // 页签 default: scene + flow folded, equal tabs, rule table.
    expect(app.strategyLayout, StrategyLayout.tabs);
    expect(find.byKey(const ValueKey<String>('strategy-palette-menu')),
        findsOneWidget);
    expect(find.text('当前场景'), findsOneWidget);
    expect(find.text('切换场景'), findsOneWidget);
    expect(find.text('复制为新模板'), findsNothing);
    expect(find.text('复制为规则模板'), findsNothing);
    for (final String label in <String>['规则表', '出口池', '规则集', '诊断']) {
      expect(
          find.byKey(ValueKey<String>('strategy-tab-$label')), findsOneWidget,
          reason: label);
    }
    // Equal-width tabs.
    final List<double> tabWidths = <double>[
      for (final String label in <String>['规则表', '出口池', '规则集', '诊断'])
        tester
            .getSize(find.byKey(ValueKey<String>('strategy-tab-$label')))
            .width,
    ];
    for (final double w in tabWidths) {
      expect(w, closeTo(tabWidths.first, 0.5));
    }
    // Equal-height tabs: 诊断副文案一行短计数，不撑高单格。
    final List<double> tabHeights = <double>[
      for (final String label in <String>['规则表', '出口池', '规则集', '诊断'])
        tester
            .getSize(find.byKey(ValueKey<String>('strategy-tab-$label')))
            .height,
    ];
    for (final double h in tabHeights) {
      expect(h, closeTo(tabHeights.first, 0.5));
    }
    expect(find.textContaining('需关注'), findsNothing);
    expect(find.text('流量走向'), findsOneWidget);
    // Flow folded summary is one line: status · TUN · rule
    // count · rule-set count.
    expect(find.textContaining('未连接'), findsWidgets);
    expect(find.textContaining('规则表'), findsWidgets);
    expect(find.textContaining('规则集'), findsWidgets);
    // Content card expanded by default, tabs inside it;
    // its title is fixed 内容区 (never the tab name, so
    // it does not duplicate the tab or change per tab).
    expect(find.text('内容区'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-content-card')),
        findsOneWidget);
    expect(find.text('批量改行为'), findsOneWidget);
    // 规则表 also goes through the shared section header
    // （副标题+新建， same height as the other tabs); the
    // stream itself does not repeat a 新建 button.
    expect(find.byKey(const ValueKey<String>('strategy-section-new-规则表')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-policy-new')),
        findsNothing);
    final double rulesHeaderHeight = tester
        .getSize(
            find.byKey(const ValueKey<String>('strategy-section-header-规则表')))
        .height;
    expect(rulesHeaderHeight, greaterThanOrEqualTo(36));
    // Scene collapsed summary: name + sub-line under the
    // title; the 切换场景 capsule sits in the bottom action
    // bar (F template), below the summary.
    final Finder sceneSwitch =
        find.byKey(const ValueKey<String>('strategy-scene-switch'));
    expect(sceneSwitch, findsOneWidget);
    expect(find.textContaining('启用'), findsWidgets);
    expect(find.textContaining('兜底'), findsWidgets);
    expect(tester.getCenter(sceneSwitch).dy,
        greaterThan(tester.getBottomLeft(find.text('当前场景')).dy));

    // Scene/flow folded by default; expand scene reveals menu+QUIC.
    expect(app.strategySceneCollapsed, isTrue);
    expect(app.strategyFlowCollapsed, isTrue);
    expect(find.text('QUIC 拦截'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-scene-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategySceneCollapsed, isFalse);
    expect(find.text('QUIC 拦截'), findsOneWidget);
    // Four equal stats, fallback pool name in full.
    for (final String label in <String>['代理', '直连', '拦截', '兜底去向']) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    // 滚动卡三区：展开后下区沉到展开内容（QUIC
    // 状态）下方，主操作「切换场景」与「更多」
    // 下区同一行、「更多」最右下。
    final Finder expandedSwitch =
        find.byKey(const ValueKey<String>('strategy-scene-switch'));
    final Finder quicStatus =
        find.byKey(const ValueKey<String>('strategy-quic-status'));
    final Finder sceneMenu =
        find.byKey(const ValueKey<String>('strategy-scene-menu'));
    expect(expandedSwitch, findsOneWidget);
    expect(quicStatus, findsOneWidget);
    expect(sceneMenu, findsOneWidget);
    expect(tester.getRect(expandedSwitch).top,
        greaterThanOrEqualTo(tester.getRect(quicStatus).bottom - 1));
    expect(tester.getCenter(expandedSwitch).dx,
        greaterThan(tester.getSize(find.byType(StrategyPage)).width / 2));
    expect(tester.getRect(sceneMenu).top,
        greaterThanOrEqualTo(tester.getRect(quicStatus).bottom - 1));
    // 下区同一行：切换场景在更多左边、不重叠。
    expect(tester.getCenter(sceneMenu).dy,
        closeTo(tester.getCenter(expandedSwitch).dy, 2));
    expect(tester.getRect(expandedSwitch).right,
        lessThanOrEqualTo(tester.getRect(sceneMenu).left + 0.5));
    await tester.ensureVisible(expandedSwitch);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(expandedSwitch);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('场景模板'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('场景模板'), findsNothing);
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('strategy-scene-menu')), -300,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey<String>('strategy-scene-menu')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-scene-menu')));
    await tester.pumpAndSettle();
    expect(find.text('复制为新模板'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('strategy-scene-fold')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey<String>('strategy-scene-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategySceneCollapsed, isTrue);
    expect(find.text('QUIC 拦截'), findsNothing);

    // Tabs reach the same sections. 四页签同内容区卡壳：
    // 卡头标题固定内容区，分区头同构（副标题+新建、
    // 同高），不重复标题。
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-出口池')));
    await tester.pump(const Duration(milliseconds: 400));
    // Same section template as the scroll sub-page, no back link.
    expect(find.byKey(const ValueKey<String>('strategy-section-template-出口池')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-section-back')),
        findsNothing);
    expect(find.byKey(const ValueKey<String>('strategy-content-card')),
        findsOneWidget);
    expect(find.text('选择器决定池内如何挑节点'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-section-new-出口池')),
        findsOneWidget);
    expect(find.text('内容区'), findsOneWidget);
    expect(
        tester
            .getSize(find
                .byKey(const ValueKey<String>('strategy-section-header-出口池')))
            .height,
        rulesHeaderHeight);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-规则集')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('strategy-content-card')),
        findsOneWidget);
    expect(find.text('供流分类引用的规则集合'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-section-new-规则集')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-诊断')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('strategy-content-card')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-section-template-诊断')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-section-back')),
        findsNothing);
    expect(find.text('命中分析与链路追踪'), findsOneWidget);
    // 诊断 has no 新建 action but its section header is
    // the same height, so content starts at the same y.
    expect(
        tester
            .getSize(find
                .byKey(const ValueKey<String>('strategy-section-header-诊断')))
            .height,
        rulesHeaderHeight);
    expect(find.text('内容区'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-diag-命中分析')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-diag-链路追踪')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-规则表')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('strategy-content-card')),
        findsOneWidget);
    expect(find.text('批量改行为'), findsOneWidget);

    // 一页滚动 via the title palette menu: layout section has
    // exactly the two layouts, no grid entry.
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-palette-menu')));
    await tester.pumpAndSettle();
    expect(find.text('布局'), findsOneWidget);
    expect(find.text('页签'), findsOneWidget);
    expect(find.text('一页滚动'), findsOneWidget);
    expect(find.textContaining('宫格'), findsNothing);
    expect(find.byKey(const ValueKey<String>('strategy-layout-grid')),
        findsNothing);
    expect(find.text('折叠'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-layout-scroll')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategyLayout, StrategyLayout.scroll);
    expect(
        find.byKey(const ValueKey<String>('strategy-tab-规则表')), findsNothing);
    // Same scene/flow/content presentation as the tabs layout.
    expect(find.text('当前场景'), findsOneWidget);
    expect(find.text('切换场景'), findsOneWidget);
    expect(find.text('流量走向'), findsOneWidget);
    expect(find.textContaining('规则表'), findsWidgets);
    expect(find.text('内容区'), findsNothing);
    expect(find.text('批量改行为'), findsOneWidget);

    // Scroll-layout sub-page header matches the tabs section
    // header (same subtitle + 添加 action).
    await tester.tap(find.byKey(const ValueKey<String>('strategy-flow-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    final Finder rulesetPill = find.text('规则集').last;
    await tester.ensureVisible(rulesetPill);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(rulesetPill);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('供流分类引用的规则集合'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-section-new-规则集')),
        findsOneWidget);
    // Same section template as tabs, plus the back link.
    expect(find.byKey(const ValueKey<String>('strategy-section-template-规则集')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-section-back')),
        findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-section-back')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('流量走向'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('card style picker enumerates strategy scope and slots',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 3600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: CardStylePicker(
              config: CardStyleConfig.factory,
              initiallyExpanded: true,
              onConfigChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final Finder strategyChip =
        find.byKey(const ValueKey<String>('card-scope-strategy'));
    expect(strategyChip, findsOneWidget);
    await tester.ensureVisible(strategyChip);
    await tester.tap(strategyChip);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
        find.byKey(const ValueKey<String>('card-strategy-slot-strategy.scene')),
        findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('card-strategy-slot-strategy.flow')),
        findsOneWidget);
    expect(find.textContaining('当前场景 · 示例'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'tab switch keeps scroll position and expanded rule; drag reorders',
      (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(780, 1600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: StrategyPage(engine: engine, controller: app)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    // Expand the first rule card (rule table reused unchanged).
    final String firstId = engine.profile.policies.first.id;
    final Finder firstCard =
        find.byKey(ValueKey<String>('policy-toggle-$firstId'));
    await tester.scrollUntilVisible(firstCard, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(firstCard);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(engine.profile.policies.first.name).last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
        find.byKey(ValueKey<String>('policy-fields-$firstId'),
            skipOffstage: false),
        findsOneWidget);

    // Scroll down, switch away and back: the page offset
    // never jumps to a per-tab remembered position (the
    // tab bar stays put), expansion kept.
    await tester.drag(find.byType(ListView).first, const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 400));
    final ScrollableState scrollable =
        tester.state<ScrollableState>(find.byType(Scrollable).first);
    final double offsetBefore = scrollable.position.pixels;
    expect(offsetBefore, greaterThan(0));
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('strategy-tab-出口池')), -300,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 300));
    final double offsetAtSwitch = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-出口池')));
    await tester.pump(const Duration(milliseconds: 400));
    // No per-tab restore: the offset is kept, only
    // clamped to the shorter tab's scroll extent (it
    // never jumps back to that tab's own remembered
    // position or to the top).
    final ScrollPosition poolsPosition =
        tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    expect(poolsPosition.pixels,
        closeTo(offsetAtSwitch.clamp(0, poolsPosition.maxScrollExtent), 1));
    expect(poolsPosition.pixels, greaterThan(0));
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-规则表')));
    await tester.pump(const Duration(milliseconds: 400));
    final ScrollableState restored =
        tester.state<ScrollableState>(find.byType(Scrollable).first);
    expect(restored.position.pixels, closeTo(poolsPosition.pixels, 1));
    expect(
        find.byKey(ValueKey<String>('policy-fields-$firstId'),
            skipOffstage: false),
        findsOneWidget,
        reason: 'expanded rule stays expanded after tab switch');

    // Drag handle reorders without fighting the outer scroll:
    // drag the first movable rule down one slot.
    final List<String> before =
        engine.profile.policies.map((p) => p.id).toList();
    await tester.ensureVisible(firstCard);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(engine.profile.policies.first.name).last);
    await tester.pump(const Duration(milliseconds: 400));
    final Finder handle = find.byIcon(Icons.drag_indicator).first;
    await tester.ensureVisible(handle);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.drag(handle, const Offset(0, 420));
    await tester.pump(const Duration(milliseconds: 600));
    final List<String> after =
        engine.profile.policies.map((p) => p.id).toList();
    expect(after, isNot(before), reason: 'drag changed rule order');
    expect(after.toSet(), before.toSet());
    expect(tester.takeException(), isNull);
  });

  testWidgets('拦截规则展开信息段不重复徽标与规则名', (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    addTearDown(() {
      engine.dispose();
      app.dispose();
    });
    final FlowPolicy block = engine.profile.policies.firstWhere(
      (FlowPolicy p) =>
          p.action.type == FlowActionType.block ||
          p.action.type == FlowActionType.reject,
    );
    tester.view.physicalSize = const Size(780, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: StrategyPage(engine: engine, controller: app)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final Finder card =
        find.byKey(ValueKey<String>('policy-toggle-${block.id}'));
    await tester.scrollUntilVisible(card, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(card);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(block.name).last);
    await tester.pump(const Duration(milliseconds: 400));
    final Finder fields =
        find.byKey(ValueKey<String>('policy-fields-${block.id}'));
    expect(fields, findsOneWidget);
    // 处置徽标已说拦截一次：信息段不再有 出口 拒绝连接 /
    // 当前 拦截，匹配也不再重复规则名。
    expect(find.descendant(of: fields, matching: find.textContaining('拒绝连接')),
        findsNothing);
    expect(
        find.descendant(of: fields, matching: find.text('当前')), findsNothing);
    expect(
        find.descendant(of: fields, matching: find.text('出口')), findsNothing);
    expect(
        find.descendant(of: fields, matching: find.textContaining(block.name)),
        findsNothing);
    expect(
        find.descendant(of: fields, matching: find.text('匹配')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
