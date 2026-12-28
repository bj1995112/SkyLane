// Home card library: model sanitising, persistence round-trip,
// edit-mode add/remove, and the optional cards rendering real
// (empty-state honest) content.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';

void main() {
  test('sanitize: null is default, unknown/dupes drop, empty honoured', () {
    expect(HomeCards.sanitize(null), HomeCards.defaults);
    expect(
      HomeCards.sanitize(<String>['exit', 'bogus', 'exit', 'traffic']),
      <String>['exit', 'traffic'],
    );
    expect(HomeCards.sanitize(<String>[]), isEmpty);
    // Legacy 'scenario' card id (removed home card) drops out.
    expect(
      HomeCards.sanitize(<String>['scenario', 'exit']),
      <String>['exit'],
    );
  });

  test('home cards persist through the store and reset to default', () async {
    final Directory dir =
        await Directory.systemTemp.createTemp('skylane_home_cards');
    addTearDown(() => dir.delete(recursive: true));
    final AppController controller =
        AppController(store: AppStore(directory: dir));
    await controller.load();
    expect(controller.homeCardIds, HomeCards.defaults);
    expect(controller.homeCardsCustomised, isFalse);

    controller.setHomeCards(<String>[
      HomeCards.latency,
      HomeCards.connection,
      HomeCards.todayTraffic,
    ]);
    await controller.flushSaves();

    final AppController reloaded =
        AppController(store: AppStore(directory: dir));
    await reloaded.load();
    expect(reloaded.homeCardIds, <String>[
      HomeCards.latency,
      HomeCards.connection,
      HomeCards.todayTraffic,
    ]);
    expect(reloaded.homeCardsCustomised, isTrue);

    reloaded.resetHomeCards();
    await reloaded.flushSaves();
    final AppController again = AppController(store: AppStore(directory: dir));
    await again.load();
    expect(again.homeCardIds, HomeCards.defaults);
    expect(again.homeCardsCustomised, isFalse);
  });

  testWidgets('edit mode adds/removes cards; optional cards render',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    tester.view.physicalSize = const Size(780, 2600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: DashboardPage(
            engine: engine,
            controller: controller,
            exits: const <ExitNode>[],
            selectedExit: null,
            onToggleConnection: () async {},
            onExitSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    // Default borrowed form.
    expect(find.text('实时流量'), findsOneWidget);
    expect(find.text('快捷操作'), findsOneWidget);
    expect(find.text('今日流量'), findsNothing);

    Future<void> reveal(Finder finder, double delta) async {
      await tester.scrollUntilVisible(
        finder,
        delta,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(finder);
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> settle() async {
      for (int i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    // Enter edit mode, open the library, add 今日流量 + 延迟.
    // （场景切换卡已移除：模板单一入口在策略页场景卡。）
    await tester.tap(find.byIcon(Icons.dashboard_customize_outlined));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('编辑首页卡片'), findsOneWidget);
    await reveal(find.text('添加卡片'), 300);
    await tester.tap(find.text('添加卡片'));
    await settle();
    expect(find.text('卡片库'), findsOneWidget);
    await tester.tap(find.text('今日流量'));
    await settle();
    expect(controller.homeCardIds.last, HomeCards.todayTraffic);

    await reveal(find.text('添加卡片'), 300);
    await tester.tap(find.text('添加卡片'));
    await settle();
    expect(find.text('场景切换'), findsNothing);
    await tester.tap(find.text('延迟'));
    await settle();
    expect(controller.homeCardIds.last, HomeCards.latency);

    // Drag the first card down: order changes and persists.
    final List<String> beforeDrag = controller.homeCardIds;
    await reveal(find.byIcon(Icons.drag_handle).first, -300);
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byIcon(Icons.drag_handle).first),
    );
    await tester.pump(const Duration(milliseconds: 100));
    for (int i = 0; i < 14; i++) {
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await settle();
    expect(controller.homeCardIds, isNot(beforeDrag));
    expect(controller.homeCardIds.toSet(), beforeDrag.toSet());

    // Remove 快捷操作 from edit mode.
    await reveal(find.byTooltip('移除快捷操作卡片'), 300);
    await tester.tap(find.byTooltip('移除快捷操作卡片'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.homeCardIds, isNot(contains(HomeCards.quickActions)));

    // Done: optional cards render with real/honest content.
    await reveal(find.text('完成'), -300);
    await tester.tap(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 400));
    await reveal(find.text('今日流量'), 300);
    expect(find.text('今日合计'), findsOneWidget);
    // No scenario card on home anymore (single entry: strategy
    // page scene card); the added latency card renders instead.
    expect(find.text('场景切换'), findsNothing);
    await reveal(find.text('延迟'), 300);
    expect(find.text('尚未导入节点'), findsWidgets);
  });
}
