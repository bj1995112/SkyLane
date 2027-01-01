// Strategy page three layouts (A tabs default / B scroll /
// C grid), slim foldable scene strip, strategy theme scope,
// and persistence. Rule table itself stays unchanged.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/strategy_layout.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/widgets/card_style_picker.dart';
import 'package:skylane/ui/widgets/card_system.dart';

void main() {
  test('layout defaults to A tabs, round-trips, unknown falls back', () {
    final StoredState fresh = StoredState();
    expect(fresh.strategyLayout, StrategyLayout.tabs);
    expect(fresh.strategySceneCollapsed, isTrue);
    expect(fresh.strategyFlowCollapsed, isTrue);
    expect(fresh.toJson().containsKey('strategyLayout'), isFalse);

    final StoredState grid = StoredState(
      strategyLayout: StrategyLayout.grid,
      strategySceneCollapsed: false,
      strategyFlowCollapsed: false,
    );
    final StoredState restored = StoredState.fromJson(grid.toJson());
    expect(restored.strategyLayout, StrategyLayout.grid);
    expect(restored.strategySceneCollapsed, isFalse);
    expect(restored.strategyFlowCollapsed, isFalse);

    expect(StrategyLayout.fromName('scroll'), StrategyLayout.scroll);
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
    expect(CardKind.strategy.previewKinds,
        <CardKind>[CardKind.strategyScene, CardKind.strategyFlow]);
    expect(CardKind.strategyScene.fields, isEmpty);
    expect(CardKind.strategyFlow.fields, isEmpty);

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

  testWidgets('A tabs default, B scroll and C grid keep every entry',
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

    // A 页签 default: scene + flow folded, equal tabs, rule table.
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
    expect(find.text('流量走向'), findsOneWidget);
    // Content card expanded by default, tabs inside it.
    expect(find.text('内容区'), findsOneWidget);
    expect(find.text('批量改行为'), findsOneWidget);

    // Scene/flow folded by default; expand scene reveals menu+QUIC.
    expect(app.strategySceneCollapsed, isTrue);
    expect(app.strategyFlowCollapsed, isTrue);
    expect(find.text('QUIC 拦截'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-scene-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategySceneCollapsed, isFalse);
    expect(find.text('QUIC 拦截'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-scene-menu')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-scene-menu')));
    await tester.pumpAndSettle();
    expect(find.text('复制为新模板'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('strategy-scene-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategySceneCollapsed, isTrue);
    expect(find.text('QUIC 拦截'), findsNothing);

    // Tabs reach the same sub-pages.
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-规则集')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('规则集'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-诊断')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('strategy-diag-命中分析')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('strategy-diag-链路追踪')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-规则表')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('批量改行为'), findsOneWidget);

    // B 滚动 via the title palette menu.
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-palette-menu')));
    await tester.pumpAndSettle();
    expect(find.text('布局'), findsOneWidget);
    expect(find.text('折叠'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-layout-scroll')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategyLayout, StrategyLayout.scroll);
    expect(
        find.byKey(const ValueKey<String>('strategy-tab-规则表')), findsNothing);
    expect(find.text('流量走向'), findsOneWidget);
    expect(find.text('批量改行为'), findsOneWidget);

    // C 宫格 via the layout menu.
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-palette-menu')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-layout-grid')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategyLayout, StrategyLayout.grid);
    expect(find.text('策略入口'), findsOneWidget);
    for (final String label in <String>['规则表', '出口池', '规则集', '诊断']) {
      expect(
          find.byKey(ValueKey<String>('strategy-grid-$label')), findsOneWidget,
          reason: label);
    }
    expect(find.text('批量改行为'), findsOneWidget);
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
  testWidgets('tab switch remembers scroll and expanded rule; drag reorders',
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

    // Scroll down, switch away and back: offset + expansion kept.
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
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-规则表')));
    await tester.pump(const Duration(milliseconds: 400));
    final ScrollableState restored =
        tester.state<ScrollableState>(find.byType(Scrollable).first);
    expect(restored.position.pixels, closeTo(offsetAtSwitch, 1));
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
    await tester.drag(handle, const Offset(0, 220));
    await tester.pump(const Duration(milliseconds: 600));
    final List<String> after =
        engine.profile.policies.map((p) => p.id).toList();
    expect(after, isNot(before), reason: 'drag changed rule order');
    expect(after.toSet(), before.toSet());
    expect(tester.takeException(), isNull);
  });
}
