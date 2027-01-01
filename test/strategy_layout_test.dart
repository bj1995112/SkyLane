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
    expect(fresh.toJson().containsKey('strategyLayout'), isFalse);

    final StoredState grid = StoredState(
      strategyLayout: StrategyLayout.grid,
      strategySceneCollapsed: false,
    );
    final StoredState restored = StoredState.fromJson(grid.toJson());
    expect(restored.strategyLayout, StrategyLayout.grid);
    expect(restored.strategySceneCollapsed, isFalse);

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

    // A 页签 default: scene strip + tabs + flow + rule table.
    expect(app.strategyLayout, StrategyLayout.tabs);
    expect(find.text('A 页签'), findsWidgets);
    expect(find.byKey(const ValueKey<String>('strategy-scene-strip')),
        findsOneWidget);
    expect(find.text('当前场景'), findsOneWidget);
    expect(find.text('切换场景'), findsOneWidget);
    for (final String label in <String>['规则表', '出口池', '规则集', '命中分析']) {
      expect(
          find.byKey(ValueKey<String>('strategy-tab-$label')), findsOneWidget,
          reason: label);
    }
    expect(find.text('流量走向'), findsOneWidget);
    expect(find.text('批量改行为'), findsOneWidget);

    // Scene strip folded by default; expand reveals stats/actions.
    expect(find.text('启用策略'), findsNothing);
    await tester.tap(find.text('展开'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategySceneCollapsed, isFalse);
    expect(find.text('启用策略'), findsOneWidget);
    expect(find.text('兜底去向'), findsOneWidget);
    await tester.tap(find.text('收起'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategySceneCollapsed, isTrue);
    expect(find.text('启用策略'), findsNothing);

    // Tabs reach the same sub-pages.
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-规则集')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('规则集'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-tab-规则表')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('批量改行为'), findsOneWidget);

    // B 滚动 via the layout menu.
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-layout-menu')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-layout-scroll')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategyLayout, StrategyLayout.scroll);
    expect(find.text('B 滚动'), findsWidgets);
    expect(
        find.byKey(const ValueKey<String>('strategy-tab-规则表')), findsNothing);
    expect(find.text('流量走向'), findsOneWidget);
    expect(find.text('批量改行为'), findsOneWidget);

    // C 宫格 via the layout menu.
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-layout-menu')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey<String>('strategy-layout-grid')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.strategyLayout, StrategyLayout.grid);
    expect(find.text('C 宫格'), findsWidgets);
    for (final String label in <String>['规则表', '出口池', '规则集', '命中分析']) {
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
}
