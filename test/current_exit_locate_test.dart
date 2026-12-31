// Current-exit truth source + locate-current + collapsed
// filter/sort: home, proxy 全部 highlight and group highlight all
// read EngineController.currentExitOf; tapping on 全部 pins the
// default pool; filters live in a drawer behind a summary
// capsule; 定位当前 stays visible.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_shell.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';

ProxyNode _node(String id, String name, String region) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
      region: region,
    );

({AppController app, EngineController engine}) _setup({
  SelectorType selector = SelectorType.manual,
  String? selected = 'n2',
  bool includeDirect = false,
  bool includeReject = false,
}) {
  final AppController app = AppController();
  app.state.manualNodes.addAll(<ProxyNode>[
    _node('n1', '节点甲', 'HK'),
    _node('n2', '节点乙', 'JP'),
    _node('n3', '节点丙', 'US'),
  ]);
  app.state.nodeLatencies['n1'] =
      NodeLatency(latencyMs: 90, checkedAt: DateTime(2026, 12, 1));
  app.state.nodeLatencies['n2'] =
      NodeLatency(latencyMs: 50, checkedAt: DateTime(2026, 12, 1));
  app.state.nodeLatencies['n3'] =
      NodeLatency(latencyMs: 70, checkedAt: DateTime(2026, 12, 1));
  app.state.activeProfile = RoutingProfile(
    id: 'p1',
    name: '测试场景',
    finalPoolId: 'pool-proxy',
    pools: <ExitPool>[
      ExitPool(
        id: 'pool-proxy',
        name: 'Proxy',
        nodeIds: <String>['n1', 'n2'],
        selectorType: selector,
        selectedNodeId: selected,
        includeDirect: includeDirect,
        includeReject: includeReject,
      ),
      // A live user pool, not the reserved AI template id:
      // an unreferenced pool-ai template is stashed as a clone
      // source and carries no current exit / chip by design.
      ExitPool(
        id: 'pool-extra',
        name: 'AI',
        nodeIds: <String>['n3'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'n3',
      ),
    ],
    policies: <FlowPolicy>[
      FlowPolicy(
        id: 'pol-1',
        name: '兜底代理',
        flowClass: FlowClass(id: 'cls-1', name: '全部'),
        poolId: 'pool-proxy',
      ),
    ],
  );
  return (app: app, engine: EngineController(app: app));
}

Widget _page(
  ({AppController app, EngineController engine}) setup, {
  String language = SkyLanguage.zhHans,
  double textScale = 1,
}) {
  return SkyL10n(
    language: language,
    child: MaterialApp(
      theme: AppTheme.light(),
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: SubscriptionsPage(
          controller: setup.app,
          engine: setup.engine,
          askImportScope: false,
          onAskImportScopeChanged: (_) {},
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(() {
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  group('currentExitOf resolver', () {
    test('manual pin, direct, reject, chain, predicted, none', () {
      final manual = _setup();
      final ExitPool pool = manual.engine.primaryPool!;
      expect(pool.id, 'pool-proxy');
      CurrentExit current = manual.engine.currentExitOf(pool);
      expect(current.node?.id, 'n2');
      expect(current.basis, CurrentExitBasis.manual);

      final direct = _setup(
        selected: kDirectMemberId,
        includeDirect: true,
      );
      current = direct.engine.currentExitOf(direct.engine.primaryPool!);
      expect(current.node, isNull);
      expect(current.basis, CurrentExitBasis.direct);

      final reject = _setup(
        selected: kRejectMemberId,
        includeReject: true,
      );
      current = reject.engine.currentExitOf(reject.engine.primaryPool!);
      expect(current.node, isNull);
      expect(current.basis, CurrentExitBasis.reject);

      // Auto with no kernel report: best measured, labelled 预计.
      final auto = _setup(selector: SelectorType.auto, selected: null);
      current = auto.engine.currentExitOf(auto.engine.primaryPool!);
      expect(current.node?.id, 'n2');
      expect(current.basis, CurrentExitBasis.predicted);

      final chainPool = ExitPool(
        id: 'chain-1',
        name: '链',
        nodeIds: <String>['n1', 'n3'],
        chainNodeIds: <String>['n1', 'n3'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'n3',
      );
      current = manual.engine.currentExitOf(chainPool);
      expect(current.node?.id, 'n3');
      expect(current.basis, CurrentExitBasis.chainLastHop);

      final empty = ExitPool(id: 'empty', name: '空');
      current = manual.engine.currentExitOf(empty);
      expect(current.node, isNull);
      expect(current.basis, CurrentExitBasis.none);
    });
  });

  testWidgets('全部： summary capsule drawer, locate, tap pins default pool',
      (WidgetTester tester) async {
    final setup = _setup();
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_page(setup));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.textContaining('全部 ·'));
    await tester.pump(const Duration(milliseconds: 400));

    // Collapsed: one summary capsule, no filter capsule row,
    // floating locate visible.
    expect(find.text('全部 · 延迟评分'), findsOneWidget);
    expect(find.text('可用'), findsNothing);
    expect(find.text('收藏'), findsNothing);
    expect(find.text('定位当前'), findsOneWidget);
    // Other pool's current node carries a small chip.
    expect(find.text('AI 当前'), findsOneWidget);

    // Drawer: filter + sort apply immediately, stays open.
    await tester.tap(find.text('全部 · 延迟评分'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('筛选与排序'), findsOneWidget);
    expect(find.text('显示范围'), findsOneWidget);
    await tester.ensureVisible(find.text('可用'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('可用'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('筛选与排序'), findsOneWidget);
    await tester.ensureVisible(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('可用 · 延迟评分'), findsOneWidget);

    // Locate current (n2) does not throw and keeps the row.
    await tester.tap(find.text('定位当前'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
    expect(find.text('节点乙'), findsWidgets);

    // Tapping another member pins the default pool manually.
    await tester.tap(find.text('节点甲').first);
    await tester.pump(const Duration(milliseconds: 400));
    final ExitPool pool = setup.engine.primaryPool!;
    expect(pool.selectorType, SelectorType.manual);
    expect(pool.selectedNodeId, 'n1');
    expect(find.textContaining('已固定默认出口'), findsOneWidget);
  });

  testWidgets('全部 tap outside default pool asks before joining',
      (WidgetTester tester) async {
    final setup = _setup();
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_page(setup));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.textContaining('全部 ·'));
    await tester.pump(const Duration(milliseconds: 400));

    // n3 is only in the AI pool: dialog first, cancel = no change.
    await tester.tap(find.text('节点丙').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('加入默认出口池？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(setup.engine.primaryPool!.selectedNodeId, 'n2');

    await tester.tap(find.text('节点丙').first);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('加入并固定'));
    await tester.pump(const Duration(milliseconds: 400));
    final ExitPool pool = setup.engine.primaryPool!;
    expect(pool.nodeIds, contains('n3'));
    expect(pool.selectedNodeId, 'n3');
    expect(pool.selectorType, SelectorType.manual);
  });

  testWidgets('pool panel: sort drawer + locate, no 收藏置顶 text',
      (WidgetTester tester) async {
    final setup = _setup();
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_page(setup));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.textContaining('分组 ·'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Proxy').first);
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('延迟 ★'), findsOneWidget);
    expect(find.text('收藏置顶'), findsNothing);
    expect(find.text('定位当前'), findsOneWidget);

    await tester.tap(find.text('延迟 ★'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('池内排序'), findsOneWidget);
    expect(find.textContaining('收藏节点始终置顶'), findsOneWidget);
    await tester.ensureVisible(find.text('名称'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('名称'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(setup.app.poolSortMode('pool-proxy'), '名称');
    await tester.ensureVisible(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('名称 ★'), findsOneWidget);

    await tester.ensureVisible(find.text('定位当前'));
    await tester.tap(find.text('定位当前'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
  });

  testWidgets('english + 2x text: summary and locate render, no overflow',
      (WidgetTester tester) async {
    final setup = _setup();
    tester.view.physicalSize = const Size(320, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _page(setup, language: SkyLanguage.english, textScale: 2),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.textContaining('All ·'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('All · Latency score'), findsOneWidget);
    expect(find.text('Locate current'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Regression: the floating nav grows with the text scale
  // (70 -> 94 at 2x) and floats above the bottom safe area, so a
  // fixed 82px capsule offset slides underneath it at large text
  // sizes and only the capsule's top half stays visible/tappable.
  testWidgets(
      '全部 locate capsule clears floating nav at 2x text + safe area, '
      'deep-scroll tap works, keyboard hides it', (WidgetTester tester) async {
    final setup = _setup();
    setup.app.state.settings.autoCheckUpdate = false;
    // Enough rows that the 全部 list really scrolls deep.
    for (int i = 4; i <= 30; i++) {
      setup.app.state.manualNodes.add(_node('n$i', '节点$i', 'HK'));
    }
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    // Real devices report the gesture-bar inset as both padding
    // and viewPadding (the nav's SafeArea consumes the former).
    tester.view.padding = const FakeViewPadding(bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      SkyL10n(
        language: SkyLanguage.zhHans,
        child: MaterialApp(
          theme: AppTheme.light(),
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: AppShell(appController: setup.app, engine: setup.engine),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byIcon(Icons.swap_horiz_outlined));
    // Let the tab entrance (350ms fade+rise) actually tick to
    // completion: one big pump is a single frame, whose ticker
    // timestamp only starts the animation — the page would
    // still sit translated down by the rise offset and the
    // capsule would measure under the nav.
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.textContaining('全部 ·'));
    await tester.pump(const Duration(milliseconds: 500));

    final Finder capsule = find.ancestor(
      of: find.text('定位当前'),
      matching: find.byType(InkWell),
    );
    expect(capsule, findsOneWidget);
    // The frosted nav bar itself (BackdropFilter fills it exactly).
    final Rect navRect = tester.getRect(find.byType(BackdropFilter));
    Rect capsuleRect = tester.getRect(capsule);
    expect(
      capsuleRect.bottom,
      lessThanOrEqualTo(navRect.top - 8),
      reason: 'capsule $capsuleRect must sit fully above nav $navRect',
    );
    expect(capsuleRect.right, lessThanOrEqualTo(390 - AppSpacing.page + 0.5));
    expect(tester.takeException(), isNull);

    // Deep in the list the capsule stays put and its centre is
    // really hit-testable (not covered by the nav).
    await tester.drag(
        find.byType(CustomScrollView).first, const Offset(0, -700));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.drag(
        find.byType(CustomScrollView).first, const Offset(0, -700));
    await tester.pump(const Duration(milliseconds: 500));
    capsuleRect = tester.getRect(capsule);
    expect(capsuleRect.bottom, lessThanOrEqualTo(navRect.top - 8));
    await tester.tapAt(capsuleRect.center);
    await tester.pump(const Duration(milliseconds: 700));
    expect(tester.takeException(), isNull);
    expect(find.text('定位当前'), findsOneWidget);

    // Keyboard up: capsule hides (existing behaviour, kept);
    // keyboard down: it comes back above the nav.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('定位当前'), findsNothing);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('定位当前'), findsOneWidget);
    expect(
      tester.getRect(capsule).bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(BackdropFilter)).top - 8),
    );

    await tester.pumpWidget(const SizedBox());
    setup.engine.dispose();
    setup.app.dispose();
  });
}
