/// Insights remodel: one colour-route card, sort sheet,
/// unified detail sheet, 加入规则 prefill into the rule editor.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/insights_page.dart';
import 'package:skylane/ui/pages/strategy_page.dart';

KernelConnectionEvent _ev(String id, String domain, String outbound, int down) =>
    KernelConnectionEvent(
      type: 0,
      id: id,
      uplinkDelta: 0,
      downlinkDelta: down,
      outbound: outbound,
      outboundType: outbound == 'direct' ? 'direct' : 'selector',
      rule: '',
      domain: domain,
      destination: '$domain:443',
      network: 'tcp',
    );

void main() {
  testWidgets('detail sheet add-rule carries domain prefill', (tester) async {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
        <KernelConnectionEvent>[_ev('a', 'api.example.com', 'direct', 2048)]));
    InsightRulePrefill? got;
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: InsightsPage(
          engine: engine,
          onAddRule: (InsightRulePrefill p) => got = p,
          onSimulateDomain: (_) {},
        ),
      ),
    ));
    await tester.pump();
    // 现在卡默认折叠：展开看完整内容（外部跳转已展开时不误折）。
    if (find
        .byKey(const ValueKey<String>('insights-now-summary'))
        .evaluate()
        .isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
      await tester.pump();
    }
    // Deleted cards stay gone; direct row is colour-labelled.
    expect(find.text('现在怎么样'), findsNothing);
    expect(find.text('流量历史'), findsNothing);
    expect(find.textContaining('直连 ·'), findsOneWidget);
    await tester.tap(find.text('api.example.com'));
    await tester.pumpAndSettle();
    expect(find.text('命中策略'), findsOneWidget);
    expect(find.text('高级信息'), findsOneWidget);
    await tester.tap(find.text('加入规则'));
    await tester.pumpAndSettle();
    expect(got?.domain, 'api.example.com');
    expect(got?.packageName, isNull);
  });

  testWidgets('sort by name ascending reorders destinations', (tester) async {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(<KernelConnectionEvent>[
      _ev('a', 'zeta.example.com', 'direct', 99999),
      _ev('b', 'alpha.example.com', 'direct', 10),
    ]));
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: InsightsPage(engine: engine)),
    ));
    await tester.pump();
    // 现在卡默认折叠：展开看完整内容（外部跳转已展开时不误折）。
    if (find
        .byKey(const ValueKey<String>('insights-now-summary'))
        .evaluate()
        .isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
      await tester.pump();
    }
    // Traffic default: zeta first.
    expect(tester.getTopLeft(find.text('zeta.example.com')).dy,
        lessThan(tester.getTopLeft(find.text('alpha.example.com')).dy));
    await tester.tap(find.textContaining('按流量'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按名称'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('alpha.example.com')).dy,
        lessThan(tester.getTopLeft(find.text('zeta.example.com')).dy));
  });

  testWidgets('strategy page opens editor prefilled from insights',
      (tester) async {
    final EngineController engine = EngineController(app: AppController());
    addTearDown(engine.dispose);
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: StrategyPage(
          engine: engine,
          rulePrefillDomain: 'api.example.com',
          rulePrefillName: 'api.example.com',
          ruleRequestId: 1,
        ),
      ),
    ));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('新建规则'), findsOneWidget);
    expect(find.text('api.example.com'), findsWidgets);
    expect(find.text('放在哪里'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });
}
