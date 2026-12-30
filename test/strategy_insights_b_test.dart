// B-package behaviour: strategy back handling, apply-status band,
// delete confirm + undo, draft guard, search drag-handle honesty;
// insights scope banner, comparison row, destination search /
// expand-all / frozen order.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/insights_page.dart';
import 'package:skylane/ui/pages/strategy_page.dart';

Future<void> pumpStrategy(
  WidgetTester tester,
  EngineController engine, {
  String? subPage,
}) async {
  tester.view.physicalSize = const Size(780, 2400);
  tester.view.devicePixelRatio = 2.0;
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
}

void main() {
  testWidgets('system back on a sub-page returns to overview, not exit',
      (WidgetTester tester) async {
    final EngineController engine = EngineController(app: AppController());
    addTearDown(engine.dispose);
    // Legacy 流策略 link lands on the merged overview rule table.
    await pumpStrategy(tester, engine, subPage: '流策略');
    expect(find.text('当前场景'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('搜索规则'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('搜索规则'), findsOneWidget);
  });

  testWidgets('saved edit shows saved-locally band while disconnected',
      (WidgetTester tester) async {
    final EngineController engine = EngineController(app: AppController());
    addTearDown(engine.dispose);
    await pumpStrategy(tester, engine);
    engine.applyProfile(
        engine.profile.copyWith(blockQuic: !engine.profile.blockQuic));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('已保存'), findsWidgets);
    expect(find.textContaining('未连接，连接后生效'), findsOneWidget);
  });

  testWidgets('delete policy asks first and undo restores it',
      (WidgetTester tester) async {
    final EngineController engine = EngineController(app: AppController());
    addTearDown(engine.dispose);
    await pumpStrategy(tester, engine, subPage: '流策略');
    final String victimId = engine.profile.policies.first.id;
    final String victimName = engine.profile.policies.first.name;

    for (int i = 0; i < 8 && find.text('搜索规则').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.enterText(find.byType(TextField).first, victimName);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text(victimName).last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(victimName).last);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.ensureVisible(find.text('删除这条策略'));
    await tester.tap(find.text('删除这条策略'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    // Confirmation dialog; cancelling keeps the policy.
    expect(find.text('删除流策略'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(engine.profile.policies.any((p) => p.id == victimId), isTrue);

    await tester.ensureVisible(find.text('删除这条策略'));
    await tester.tap(find.text('删除这条策略'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(engine.profile.policies.any((p) => p.id == victimId), isFalse);
    expect(find.text('撤销'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(engine.profile.policies.any((p) => p.id == victimId), isTrue);
    expect(engine.profile.policies.first.id, victimId);
  });

  testWidgets('dirty editor sheet confirms before discarding',
      (WidgetTester tester) async {
    final EngineController engine = EngineController(app: AppController());
    addTearDown(engine.dispose);
    await pumpStrategy(tester, engine, subPage: '流策略');
    for (int i = 0; i < 8 && find.text('搜索规则').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.enterText(
        find.byType(TextField).first, engine.profile.policies.first.name);
    await tester.pump(const Duration(milliseconds: 300));
    await tester
        .ensureVisible(find.text(engine.profile.policies.first.name).last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester
        .tap(find.text(engine.profile.policies.first.name).last);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    // First text field in the sheet is the policy name.
    await tester.enterText(find.byType(TextField).last, '改过的名字');
    await tester.pump();
    await tester.ensureVisible(find.text('取消').last);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('删除这条策略'), findsOneWidget);
    await tester.ensureVisible(find.text('取消').last);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('删除这条策略'), findsNothing);
    // Nothing was saved.
    expect(
      engine.profile.policies.any((p) => p.name == '改过的名字'),
      isFalse,
    );
  });

  testWidgets('search-mode drag handle explains instead of faking drag',
      (WidgetTester tester) async {
    final EngineController engine = EngineController(app: AppController());
    addTearDown(engine.dispose);
    await pumpStrategy(tester, engine, subPage: '流策略');
    final String name = engine.profile.policies.first.name;
    await tester.scrollUntilVisible(find.text('搜索规则'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.enterText(find.byType(TextField).first, name);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byIcon(Icons.drag_indicator), findsWidgets);
    await tester.tap(find.byIcon(Icons.drag_indicator).first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('搜索时不可拖拽，清空搜索后恢复调序'), findsOneWidget);
  });

  testWidgets(
      'insights: scope banner, comparison, search, expand, frozen order',
      (WidgetTester tester) async {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    KernelConnectionEvent ev(String id, String domain, int down) =>
        KernelConnectionEvent(
          type: 0,
          id: id,
          uplinkDelta: 0,
          downlinkDelta: down,
          outbound: 'direct',
          outboundType: 'direct',
          rule: '',
          domain: domain,
          destination: '$domain:443',
          network: 'tcp',
        );
    engine.debugIngestKernelEvent(
      KernelConnectionsEvent(<KernelConnectionEvent>[
        for (int i = 0; i < 10; i++)
          ev('c$i', 'host$i.example.com', (10 - i) * 1024),
      ]),
    );
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: InsightsPage(engine: engine)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('现在怎么样'), findsOneWidget);
    expect(find.textContaining('本次会话'), findsWidgets);
    // Scope detail lives behind the info entry, not a long banner.
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('已关闭保留最近 500 条'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pump(const Duration(milliseconds: 300));
    // History comparison is inside the collapsed history layer.
    await tester.scrollUntilVisible(find.text('流量历史'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('展开').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.scrollUntilVisible(find.text('今日（未满一天）'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('今日（未满一天）'), findsOneWidget);
    expect(find.text('近 7 天日均'), findsOneWidget);
    expect(find.text('峰值日（近 30 天）'), findsOneWidget);

    // Destinations page at 8; 显示更多 grows the cap by a page.
    await tester.scrollUntilVisible(find.text('host0.example.com'), -300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('host9.example.com'), findsNothing);
    await tester.scrollUntilVisible(find.text('显示更多（已显示 8 / 10）'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('显示更多（已显示 8 / 10）'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('host9.example.com'), findsOneWidget);

    // Frozen order: host9 suddenly becomes the busiest, but rows
    // must not jump until the user re-sorts.
    final double host0Y = tester.getTopLeft(find.text('host0.example.com')).dy;
    engine.debugIngestKernelEvent(
      KernelConnectionsEvent(<KernelConnectionEvent>[
        ev('c9', 'host9.example.com', 1024 * 1024),
      ]),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getTopLeft(find.text('host0.example.com')).dy, host0Y);
    expect(find.textContaining('顺序已固定'), findsWidgets);
    await tester.tap(find.text('重排').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.getTopLeft(find.text('host9.example.com')).dy,
      lessThan(tester.getTopLeft(find.text('host0.example.com')).dy),
    );

    // Destination search filters.
    await tester.enterText(
        find.widgetWithText(TextField, '搜索应用 / 目的地 / 出口 / 策略'), 'host3');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('host3.example.com'), findsOneWidget);
    expect(find.text('host0.example.com'), findsNothing);
  });

  testWidgets('english key copy on both pages', (WidgetTester tester) async {
    final EngineController engine = EngineController(app: AppController());
    addTearDown(engine.dispose);
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: SkyL10n(
          language: 'en',
          child: Scaffold(body: StrategyPage(engine: engine)),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Current scene'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Rule table'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Rule table'), findsWidgets);
    expect(find.textContaining('apply on connect'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: SkyL10n(
          language: 'en',
          child: Scaffold(body: InsightsPage(engine: engine)),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Right now'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Traffic history'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Traffic history'), findsOneWidget);
    expect(find.textContaining('7 days'), findsWidgets);
    await tester.tap(find.text('Expand').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.scrollUntilVisible(find.text('Today (partial)'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Today (partial)'), findsOneWidget);
  });
}
