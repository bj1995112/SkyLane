// Widget test: strategy overview — gradient scene card,
// traffic-flow chain opening sub-pages, grouped policy list whose
// switch toggles a policy in place, and scene apply refreshing
// the overview immediately.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/strategy_page.dart';

void main() {
  testWidgets('overview scene card, chain and policy cards',
      (WidgetTester tester) async {
    final EngineController engine = EngineController(app: AppController());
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

    // Gradient scene card + traffic-flow chain.
    expect(find.text('当前场景'), findsOneWidget);
    expect(find.text('切换场景'), findsOneWidget);
    expect(find.text('工作原理'), findsNothing);
    expect(find.text('流量走向'), findsOneWidget);
    expect(find.text('流量入口'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-flow-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('流量入口'), findsOneWidget);

    // Flow stages + secondary pills: all entries preserved.
    for (final String label in <String>[
      '规则表',
      '出口池',
      '规则集',
      '诊断',
      '批量改行为',
    ]) {
      expect(find.text(label), findsWidgets, reason: label);
    }

    // Grouped policy list with per-row switches.
    expect(find.text('规则表'), findsWidgets);
    expect(find.byType(Switch), findsWidgets);
    final String firstId = engine.profile.policies.first.id;
    final bool wasEnabled = engine.profile.policies.first.enabled;
    await tester.scrollUntilVisible(find.byType(Switch).first, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byType(Switch).first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      engine.profile.policies.firstWhere((p) => p.id == firstId).enabled,
      !wasEnabled,
    );

    // Batch behaviour sheet lists dispositions for reassignment.
    await tester.scrollUntilVisible(find.text('批量改行为'), -200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('批量改行为'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('条策略'), findsWidgets);
    await tester.tapAt(const Offset(10, 10));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('applying a scene closes sheets and refreshes overview',
      (WidgetTester tester) async {
    final EngineController engine = EngineController(app: AppController());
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
    final String beforeId = engine.profile.id;
    final String beforeName = engine.profile.name;

    // Open templates, pick a different scene, apply from preview.
    await tester.tap(find.text('切换场景'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('场景模板'), findsOneWidget);
    // Tap 应用 on the first scenario card that is not current:
    // cards are horizontal; scroll until an 应用 button is visible.
    final Finder applyButtons = find.text('应用');
    expect(applyButtons, findsWidgets);
    await tester.ensureVisible(applyButtons.first);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(applyButtons.first);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    // Preview sheet with sticky apply bar.
    final Finder confirm = find.textContaining('应用「');
    expect(confirm, findsOneWidget);
    await tester.tap(confirm);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));

    // Both sheets closed, overview shows the new scene at once.
    expect(find.text('场景模板'), findsNothing);
    expect(find.text('当前场景'), findsOneWidget);
    expect(engine.profile.id, isNot(beforeId));
    expect(find.text(engine.profile.name), findsWidgets);
    expect(find.text(beforeName), findsNothing);
  });
}
