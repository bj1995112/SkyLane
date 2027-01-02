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
import 'temp_dir_cleanup.dart';

void main() {
  test('sanitize: null is default, unknown/dupes drop, empty honoured', () {
    expect(HomeCards.sanitize(null), HomeCards.defaults);
    expect(
      HomeCards.sanitize(<String>['exit', 'bogus', 'exit', 'traffic']),
      <String>['exit', 'trafficSession'],
    );
    // Legacy traffic + session merge into one card at first position.
    expect(
      HomeCards.sanitize(<String>['session', 'exit', 'traffic']),
      <String>['trafficSession', 'exit'],
    );
    expect(HomeCards.sanitize(<String>[]), isEmpty);
    // Legacy 'scenario' card id (removed home card) drops out.
    expect(
      HomeCards.sanitize(<String>['scenario', 'exit']),
      <String>['exit'],
    );
    // Deleted/merged cards: connections + quickActions drop,
    // todayTraffic merges into trafficSession, latency into exit.
    expect(
      HomeCards.sanitize(
          <String>['connections', 'quickActions', 'todayTraffic', 'latency']),
      <String>['trafficSession', 'exit'],
    );
    expect(HomeCards.all, <String>[
      'connection',
      'exit',
      'trafficSession',
      'otherRoutes',
      'network',
    ]);
  });

  test('home cards persist through the store and reset to default', () async {
    final Directory dir =
        await Directory.systemTemp.createTemp('skylane_home_cards');
    addTearDown(() => dir.deleteTemp());
    final AppController controller =
        AppController(store: AppStore(directory: dir));
    await controller.load();
    expect(controller.homeCardIds, HomeCards.defaults);
    expect(controller.homeCardsCustomised, isFalse);

    controller.setHomeCards(<String>[
      HomeCards.network,
      HomeCards.connection,
      HomeCards.trafficSession,
    ]);
    await controller.flushSaves();

    final AppController reloaded =
        AppController(store: AppStore(directory: dir));
    await reloaded.load();
    expect(reloaded.homeCardIds, <String>[
      HomeCards.network,
      HomeCards.connection,
      HomeCards.trafficSession,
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
    expect(find.text('流量与会话'), findsOneWidget);
    expect(find.text('快捷操作'), findsNothing);
    expect(find.text('今日流量'), findsOneWidget);

    Future<void> reveal(Finder finder, double delta) async {
      try {
        await tester.scrollUntilVisible(
          finder,
          delta,
          scrollable: find.byType(Scrollable).first,
        );
      } on StateError {
        // Target sits the other way (tall cards + retained
        // scroll position after reordering): jump to the far
        // end and scroll back.
        await tester.drag(
          find.byType(Scrollable).first,
          Offset(0, delta > 0 ? 3000 : -3000),
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.scrollUntilVisible(
          finder,
          delta,
          scrollable: find.byType(Scrollable).first,
        );
      }
      await tester.ensureVisible(finder);
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> settle() async {
      for (int i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    // Enter edit mode: library now only holds cards not on the
    // home (defaults cover the whole library), so remove 网络
    // first, then add it back from the library.
    await tester.tap(find.byIcon(Icons.dashboard_customize_outlined));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('编辑首页卡片'), findsOneWidget);
    await reveal(find.byTooltip('移除网络出口卡片'), 300);
    await tester.tap(find.byTooltip('移除网络出口卡片'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.homeCardIds, isNot(contains(HomeCards.network)));
    await reveal(find.text('添加卡片'), 300);
    await tester.tap(find.text('添加卡片'));
    await settle();
    expect(find.text('卡片库'), findsOneWidget);
    // No standalone 今日流量 card in the library (the label now
    // lives as a stat inside the traffic card behind the sheet).
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('今日流量'),
      ),
      findsNothing,
    );
    expect(find.text('延迟'), findsNothing);
    await tester.tap(find.text('网络出口'));
    await settle();
    expect(controller.homeCardIds.last, HomeCards.network);

    // Drag the first card down: order changes and persists.
    final List<String> beforeDrag = controller.homeCardIds;
    await reveal(find.byIcon(Icons.drag_indicator).first, -300);
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byIcon(Icons.drag_indicator).first),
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

    // Done: merged sections render inside their host cards.
    await reveal(find.text('完成'), -300);
    await tester.tap(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 400));
    // Back to the top first: the taller traffic card may sit
    // above the retained scroll position after reordering.
    await tester.drag(
      find.byType(Scrollable).first,
      const Offset(0, 3000),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await reveal(find.text('今日流量'), 300);
    expect(find.text('今日流量'), findsOneWidget);
    expect(find.text('场景切换'), findsNothing);
    await reveal(find.text('默认出口'), 300);
    expect(find.text('默认出口'), findsOneWidget);
    expect(find.text('最快节点'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
  });
}
