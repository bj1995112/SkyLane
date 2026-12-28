// Widget test: merged strategy overview — scene card, flow chain
// segments opening their sub-pages, and the policy card stream
// whose switch toggles a policy in place.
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

    // Scene card + one-line explanation (no how-it-works long card).
    expect(find.text('当前场景'), findsOneWidget);
    expect(find.text('切换场景'), findsOneWidget);
    expect(find.text('工作原理'), findsNothing);
    expect(find.textContaining('流量先按分类匹配'), findsOneWidget);

    // Flow chain segments and preserved secondary entries.
    expect(find.text('流量链'), findsOneWidget);
    expect(find.text('流量'), findsOneWidget);
    expect(find.text('流分类'), findsOneWidget);
    expect(find.text('流行为'), findsOneWidget);
    expect(find.text('出口池'), findsOneWidget);
    expect(find.textContaining('规则集 '), findsWidgets);
    expect(find.text('命中分析'), findsOneWidget);

    // Policy card stream with per-card switches.
    expect(find.text('策略顺序'), findsOneWidget);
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

    // Chain segment opens its editor sub-page; back returns.
    await tester.scrollUntilVisible(find.text('流分类'), -200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('流分类'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('按特征把连接归入用途分组'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.chevron_left).first);
    await tester.pump(const Duration(milliseconds: 400));
    // Scroll position is retained; drag back to the scene card.
    for (int i = 0; i < 6 && find.text('当前场景').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, 600));
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('当前场景'), findsOneWidget);
  });
}
