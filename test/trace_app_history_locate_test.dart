// 链路追踪应用测试历史 + 指定节点定位统一设计：
// - traceAppHistory persists (name + package, newest first,
//   deduped, capped), engine record/remove, chips fill + delete.
// - NodePickerList （规则编辑手动指定节点） delegates to the
//   unified NodeTemplate: 当前指定 banner header, and the
//   template ◎ locate capsule scrolls the bounded list to the
//   designated row.
// - PoolExpansionPanel shows the same banner design （当前节点 +
//   basis) as information only: no member list, no locate
//   button; choosing nodes goes through 编辑出口池.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/widgets/node_picker.dart';
import 'package:skylane/ui/widgets/pool_expansion_panel.dart';

ExitNode _exitNode(int i) => ExitNode(
      id: 'n$i',
      name: '节点 ${i.toString().padLeft(2, '0')}',
      regionCode: 'JP',
      regionName: '日本',
      city: '',
      protocol: 'VLESS',
      // Latency rises with i so the default 延迟 sort keeps the
      // numeric order and n35 really is deep in the list.
      latencyMs: 40 + i,
      jitterMs: 0,
      lossPercent: 0,
      score: 80,
      loadPercent: 0,
      uptimePercent: 0,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '',
      sourceName: '手动添加',
      latencyLabel: '${40 + i} ms',
    );

void main() {
  setUpAll(() {
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  group('traceAppHistory persistence', () {
    test('round-trips; old state without the key loads empty', () {
      final AppSettings restored = AppSettings.fromJson(
        AppSettings(traceAppHistory: const <TraceAppHistoryEntry>[
          TraceAppHistoryEntry(name: '微信', packageName: 'com.tencent.mm'),
          TraceAppHistoryEntry(name: '哔哩哔哩', packageName: 'tv.danmaku.bili'),
        ]).toJson(),
      );
      expect(
        restored.traceAppHistory.map((TraceAppHistoryEntry e) => e.packageName),
        <String>['com.tencent.mm', 'tv.danmaku.bili'],
      );
      expect(restored.traceAppHistory.first.name, '微信');
      expect(
          AppSettings.fromJson(<String, dynamic>{}).traceAppHistory, isEmpty);
    });

    test('parse drops junk, dedupes by package, caps at 12', () {
      final AppSettings restored = AppSettings.fromJson(<String, dynamic>{
        'traceAppHistory': <Object?>[
          <String, dynamic>{'name': '', 'packageName': 'com.a'},
          <String, dynamic>{'name': '重复', 'packageName': 'com.a'},
          <String, dynamic>{'name': '无包名', 'packageName': ''},
          'junk',
          for (int i = 0; i < 15; i++)
            <String, dynamic>{'name': '应用$i', 'packageName': 'com.app$i'},
        ],
      });
      expect(restored.traceAppHistory, hasLength(12));
      // Missing display name falls back to the package name; the
      // newest (first) duplicate wins.
      expect(restored.traceAppHistory.first.name, 'com.a');
      expect(
        restored.traceAppHistory
            .where((TraceAppHistoryEntry e) => e.packageName == 'com.a'),
        hasLength(1),
      );
    });

    test('engine records newest-first, dedupes, caps, deletes one', () {
      final AppController app = AppController();
      final EngineController engine = EngineController(app: app);
      addTearDown(engine.dispose);
      addTearDown(app.dispose);
      engine.recordTraceAppHistory(name: '微信', packageName: 'com.tencent.mm');
      engine.recordTraceAppHistory(
          name: '哔哩哔哩', packageName: 'tv.danmaku.bili');
      // Re-testing refreshes the name and moves it back to front.
      engine.recordTraceAppHistory(name: '微信新版', packageName: 'com.tencent.mm');
      expect(
        engine.traceAppHistory.map((TraceAppHistoryEntry e) => e.packageName),
        <String>['com.tencent.mm', 'tv.danmaku.bili'],
      );
      expect(engine.traceAppHistory.first.name, '微信新版');
      engine.removeTraceAppHistory('com.tencent.mm');
      expect(
        engine.traceAppHistory.map((TraceAppHistoryEntry e) => e.packageName),
        <String>['tv.danmaku.bili'],
      );
      for (int i = 0; i < 15; i++) {
        engine.recordTraceAppHistory(name: '应用$i', packageName: 'com.app$i');
      }
      expect(engine.traceAppHistory, hasLength(12));
      expect(engine.traceAppHistory.first.packageName, 'com.app14');
      // Blank package never records.
      engine.recordTraceAppHistory(name: '空', packageName: '  ');
      expect(engine.traceAppHistory, hasLength(12));
    });
  });

  testWidgets('picker banner + template ◎ capsule locates designated row',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: NodePickerList(
              nodes: <ExitNode>[for (int i = 1; i <= 40; i++) _exitNode(i)],
              selectedId: 'n35',
              onSelected: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    // Banner names the pick before any scrolling; locating is
    // the template ◎ capsule, not a banner button.
    expect(find.byKey(const ValueKey<String>('node-picker-current-banner')),
        findsOneWidget);
    expect(find.text('当前指定'), findsOneWidget);
    expect(find.text('定位已选'), findsNothing);
    expect(find.byKey(const ValueKey<String>('node-template-locate')),
        findsOneWidget);
    // Banner shows the designated node; its row is deep in
    // the list and not built yet.
    expect(find.text('节点 35'), findsOneWidget);
    expect(find.textContaining('日本 · VLESS · 75 ms'), findsOneWidget);

    // ◎ capsule scrolls only the bounded list to the row.
    final Rect listRect = tester.getRect(find.byType(ListView));
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-locate')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    final Rect rowRect = tester.getRect(
      find.ancestor(
        of: find.text('节点 35').last,
        matching: find.byType(NodePickerRow),
      ),
    );
    expect(rowRect.top, greaterThanOrEqualTo(listRect.top));
    expect(rowRect.bottom, lessThanOrEqualTo(listRect.bottom + 1));
    expect(find.text('节点 01'), findsNothing);

    // A search hiding the pick: clear it via its × tag, then
    // ◎ re-locates the designated row.
    await tester.enterText(find.byType(TextField).first, '节点 01');
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // 定位后列表在深处，搜索过滤后先滚回顶部
    // 带出结果行（滚动卡行变高后更明显）。
    for (int i = 0; i < 8 && find.text('节点 01').evaluate().length < 2; i++) {
      await tester.dragFrom(const Offset(195, 450), const Offset(0, 400));
      await tester.pump(const Duration(milliseconds: 300));
    }
    // Row + the search field's own text + the condition tag.
    expect(find.text('节点 01'), findsNWidgets(2));
    expect(find.text('节点 35'), findsOneWidget); // banner only
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-tag-query')));
    await tester.pump(const Duration(milliseconds: 300));
    // 胶囊在短列表时隐藏，清搜索后要滚一次才重现
    // （node_template _canScroll 整合项）。
    for (int i = 0;
        i < 8 &&
            find
                .byKey(const ValueKey<String>('node-template-locate'))
                .evaluate()
                .isEmpty;
        i++) {
      await tester.dragFrom(const Offset(195, 450), const Offset(0, -400));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-locate')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller!.text,
      isEmpty,
    );
    final Rect relocated = tester.getRect(
      find.ancestor(
        of: find.text('节点 35').last,
        matching: find.byType(NodePickerRow),
      ),
    );
    expect(relocated.top, greaterThanOrEqualTo(listRect.top));
    expect(relocated.bottom, lessThanOrEqualTo(listRect.bottom + 1));
    // Let the locate glow timer finish.
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('picker with no pick says so in the banner',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: NodePickerList(
            nodes: <ExitNode>[_exitNode(1), _exitNode(2)],
            selectedId: null,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('当前指定'), findsOneWidget);
    expect(find.text('尚未指定节点'), findsOneWidget);
    // Short list: no locate capsule, no banner locate button.
    expect(find.text('定位已选'), findsNothing);
    expect(find.byKey(const ValueKey<String>('node-template-locate')),
        findsNothing);
  });

  testWidgets('banner survives 320px + 2x text with a long node name',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: NodePickerList(
            nodes: <ExitNode>[_exitNode(1), _exitNode(2)],
            selectedId: 'n1',
            onSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('当前指定'), findsOneWidget);
    expect(find.text('定位已选'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pool panel banner: current node + basis, no list/locate',
      (WidgetTester tester) async {
    final AppController app = AppController();
    addTearDown(app.dispose);
    app.state.manualNodes.addAll(<ProxyNode>[
      for (int i = 1; i <= 3; i++)
        ProxyNode(
          id: 'n$i',
          name: '节点 ${i.toString().padLeft(2, '0')}',
          protocol: ProxyProtocol.vless,
          server: 'n$i.example.com',
          port: 443,
          uuid: '00000000-0000-4000-8000-000000000001',
          region: 'JP',
        ),
    ]);
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: PoolExpansionPanel(
              group: const ExitGroup(
                id: 'pool-main',
                name: 'Proxy',
                purpose: '',
                mode: '手动选择',
                candidateIds: <String>['n1', 'n2', 'n3'],
                selectedExitId: 'n2',
                ruleCount: 0,
                description: '',
              ),
              nodes: <ExitNode>[_exitNode(1), _exitNode(2), _exitNode(3)],
              isPool: false,
              connected: false,
              controller: app,
              onEditPool: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(CurrentNodeBanner), findsOneWidget);
    expect(find.text('本池当前节点'), findsOneWidget);
    // Only the banner names the current node; no member
    // rows list the other nodes.
    expect(find.text('节点 02'), findsOneWidget);
    expect(find.text('节点 01'), findsNothing);
    expect(find.text('节点 03'), findsNothing);
    expect(find.textContaining('手动固定 · VLESS'), findsOneWidget);
    expect(find.textContaining('成员 3 个 · 健康'), findsOneWidget);
    expect(find.textContaining('实际走向：本机 →'), findsOneWidget);
    // No locate entry in the expansion.
    expect(find.text('定位当前'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('trace app history chips fill and delete single entries',
      (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    addTearDown(engine.dispose);
    addTearDown(app.dispose);
    app.state.settings.traceAppHistory.addAll(const <TraceAppHistoryEntry>[
      TraceAppHistoryEntry(name: '微信', packageName: 'com.tencent.mm'),
      TraceAppHistoryEntry(name: '哔哩哔哩', packageName: 'tv.danmaku.bili'),
    ]);
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: StrategyPage(engine: engine, controller: app, traceOnly: true),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.textContaining('最近测过'), findsOneWidget);
    final Finder wechatChip =
        find.byKey(const ValueKey<String>('trace-app-history-com.tencent.mm'));
    final Finder biliChip =
        find.byKey(const ValueKey<String>('trace-app-history-tv.danmaku.bili'));
    expect(wechatChip, findsOneWidget);
    expect(biliChip, findsOneWidget);

    // Tap the chip body (not its ×) fills the app + checks 应用.
    await tester.tapAt(tester.getTopLeft(biliChip) + const Offset(36, 22));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('tv.danmaku.bili'), findsOneWidget);
    final Checkbox appCheck = tester.widget<Checkbox>(
      find.byKey(const ValueKey<String>('trace-check-app')),
    );
    expect(appCheck.value, isTrue);

    // × deletes only that entry; the filled selection stays.
    await tester.tap(
      find.byKey(
          const ValueKey<String>('trace-app-history-delete-com.tencent.mm')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(wechatChip, findsNothing);
    expect(biliChip, findsOneWidget);
    expect(
      engine.traceAppHistory.map((TraceAppHistoryEntry e) => e.packageName),
      <String>['tv.danmaku.bili'],
    );
    expect(find.text('tv.danmaku.bili'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
