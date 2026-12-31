/// 首页流量卡 → 洞察落点 (shell wiring): 应用进入 lands on 按应用,
/// 代理 / 直连 / 未知 counts land on 连接 with that route filter.
/// Every tap bumps the shell's request id, so repeating the same
/// jump after manually moving 洞察 elsewhere re-applies the landing
/// instead of being swallowed as an unchanged-prop rebuild — for
/// both the first mount (洞察 never visited) and later returns.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_shell.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';

void main() {
  setUpAll(() {
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  testWidgets('traffic card taps land on insights detail every time',
      (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController app = AppController();
    app.state.settings.autoCheckUpdate = false;
    // Traffic card defaults collapsed; this test taps its
    // expanded flow tiles.
    app.setHomeTrafficCollapsed(false);
    final EngineController engine =
        EngineController(app: app, store: MemoryEngineStateStore());
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: AppShell(appController: app, engine: engine),
    ));
    await tester.pump(const Duration(milliseconds: 300));

    Future<void> tapFlow(String key) async {
      final Finder tile = find.byKey(ValueKey<String>(key));
      expect(tile, findsOneWidget, reason: 'flow tile $key on home');
      await Scrollable.ensureVisible(tester.element(tile),
          alignment: 0.25, duration: Duration.zero);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(tile);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
    }

    Future<void> goHome() async {
      // Floating nav first tab （首页）: 70px bar, 10px bottom gap,
      // five equal tabs across 420px.
      await tester.tapAt(const Offset(42, 1600 - 45));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
    }

    Future<void> moveInsightsToDestinations() async {
      await tester.tap(find.text('目的地 0'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('暂无目的地数据'), findsOneWidget);
    }

    // 应用进入 → 按应用 (洞察 first mount via the jump itself).
    await tapFlow('traffic-flow-apps');
    expect(find.text('暂无按应用数据'), findsOneWidget);

    // Manually move 洞察 away, go home, tap the same tile again:
    // the bumped request id must re-land on 按应用.
    await moveInsightsToDestinations();
    await goHome();
    await tapFlow('traffic-flow-apps');
    expect(find.text('暂无按应用数据'), findsOneWidget);
    expect(find.text('暂无目的地数据'), findsNothing);

    // 代理 count → 连接 + 代理 filter.
    await goHome();
    await tapFlow('traffic-flow-proxy');
    expect(find.textContaining('筛选：走代理 · 显示 0/0'), findsOneWidget);
    expect(find.text('暂无连接明细'), findsOneWidget);
    expect(find.text('暂无目的地数据'), findsNothing);
    expect(find.text('暂无按应用数据'), findsNothing);

    // 直连 count → 连接 + 直连 filter (after moving 洞察 away).
    await moveInsightsToDestinations();
    await goHome();
    await tapFlow('traffic-flow-direct');
    expect(find.textContaining('筛选：直连 · 显示 0/0'), findsOneWidget);
    expect(find.text('暂无连接明细'), findsOneWidget);
    expect(find.text('暂无目的地数据'), findsNothing);

    // 未知 count → 连接 + 未知去向 filter.
    await moveInsightsToDestinations();
    await goHome();
    await tapFlow('traffic-flow-unknown');
    expect(find.textContaining('筛选：未知 · 显示 0/0'), findsOneWidget);
    expect(find.text('暂无连接明细'), findsOneWidget);
    expect(find.text('暂无目的地数据'), findsNothing);
    expect(find.text('暂无按应用数据'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    engine.dispose();
    app.dispose();
  });
}
