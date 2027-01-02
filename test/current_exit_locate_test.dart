// Current-exit truth source + NodeTemplate browse on 全部:
// home, proxy 全部 current label and group highlight all read
// EngineController.currentExitOf; tapping on 全部 pins the
// default pool; filters collapse to the template filter bar
// with removable × tags; locate/jump capsule floats inside
// the template list (hidden when it cannot scroll).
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
        name: '兜底池',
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

  testWidgets('全部 browse: filter tags, current label, tap expands, button pins',
      (WidgetTester tester) async {
    final setup = _setup();
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_page(setup));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.textContaining('全部 ·'));
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // Template browse: collapsed filter bar, no pool
    // attributes/checkboxes, current = 兜底池出口 labelled
    // once, other pool's current node carries a chip.
    expect(find.byKey(const ValueKey<String>('node-template-filter-toggle')),
        findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('当前选中'), findsOneWidget);
    expect(find.textContaining('当前是兜底池（默认出口）的出口'), findsOneWidget);
    expect(find.text('AI 当前'), findsOneWidget);
    // Short list fits without scrolling (probe row moved to
    // the shell operation row): floating capsule stays hidden.
    expect(find.byKey(const ValueKey<String>('node-template-capsule')),
        findsNothing);
    expect(find.text('节点乙'), findsWidgets);

    // Filter panel: 显示范围可用 applies immediately; collapsed
    // again it shows as a removable × tag.
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-filter-toggle')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('显示范围'), findsOneWidget);
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('node-template-chip-scope-usable')));
    await tester.tap(
        find.byKey(const ValueKey<String>('node-template-chip-scope-usable')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-filter-toggle')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('node-template-tag-scope')),
        findsOneWidget);
    expect(find.textContaining('显示范围·可用'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-tag-scope')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('node-template-tag-scope')),
        findsNothing);

    // Tapping another member only expands; selectedNodeId
    // does not move. The 「设为当前」 button pins manually.
    await tester.ensureVisible(find.text('节点甲').first);
    await tester.pump(const Duration(milliseconds: 300));
    final String? beforeTap = setup.engine.primaryPool!.selectedNodeId;
    await tester.tap(find.text('节点甲').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(setup.engine.primaryPool!.selectedNodeId, beforeTap);
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('node-template-set-current-n1')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-set-current-n1')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final ExitPool pool = setup.engine.primaryPool!;
    expect(pool.selectorType, SelectorType.manual);
    expect(pool.selectedNodeId, 'n1');
    expect(find.textContaining('已固定默认出口'), findsOneWidget);
  });

  testWidgets('全部 设为当前 outside default pool asks before joining',
      (WidgetTester tester) async {
    final setup = _setup();
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_page(setup));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.textContaining('全部 ·'));
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // n3 is only in the AI pool: card tap only expands,
    // the button asks first, cancel = no change.
    await tester.tap(find.text('节点丙').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('加入默认出口池？'), findsNothing);
    expect(setup.engine.primaryPool!.selectedNodeId, 'n2');
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey<String>('node-template-set-current-n3')),
      200,
      scrollable: find
          .ancestor(
            of: find.byKey(
              const ValueKey<String>('node-template-set-current-n3'),
            ),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-set-current-n3')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('加入默认出口池？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(setup.engine.primaryPool!.selectedNodeId, 'n2');

    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-set-current-n3')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('加入并固定'));
    await tester.pump(const Duration(milliseconds: 400));
    final ExitPool pool = setup.engine.primaryPool!;
    expect(pool.nodeIds, contains('n3'));
    expect(pool.selectedNodeId, 'n3');
    expect(pool.selectorType, SelectorType.manual);
  });

  testWidgets('pool panel: information only, no list/sort/locate',
      (WidgetTester tester) async {
    final setup = _setup();
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_page(setup));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.textContaining('出口 ·'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('兜底池').first);
    await tester.pump(const Duration(milliseconds: 400));

    // Expansion lists no members: no sort capsule, no
    // locate, no search, no member rows. Information +
    // operations + the edit-entry note instead.
    expect(find.text('延迟 ★'), findsNothing);
    expect(find.text('收藏置顶'), findsNothing);
    expect(find.text('定位当前'), findsNothing);
    expect(find.text('搜索池内节点'), findsNothing);
    expect(find.text('池内节点'), findsNothing);
    expect(find.textContaining('实际走向：本机 →'), findsOneWidget);

    // The member list lives in the editor sheet.
    await tester.ensureVisible(find.text('编辑').first);
    await tester.tap(find.text('编辑').first);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('节点甲'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('english + 2x text: template browse renders, no overflow',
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
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // NodeTemplate browse labels are the template's own
    // (not yet localized); the card head is. No overflow.
    // Expanded sections are lazy slivers: at 2x text the
    // template section builds only as it nears the viewport.
    expect(find.text('All nodes'), findsWidgets);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey<String>('node-template-filter-toggle')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey<String>('node-template-filter-toggle')),
        findsOneWidget);
    expect(find.textContaining('延迟评分'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  // The template capsule floats inside the NodeTemplate
  // list (not a page overlay): after scrolling the page so
  // the template box is on screen, the capsule sits fully
  // above the floating nav and its locate button is really
  // hit-testable at 2x text + safe area.
  testWidgets('全部 template capsule clears floating nav at 2x text + safe area',
      (WidgetTester tester) async {
    final setup = _setup();
    setup.app.state.settings.autoCheckUpdate = false;
    for (int i = 4; i <= 30; i++) {
      setup.app.state.manualNodes.add(_node('n$i', '节点$i', 'HK'));
    }
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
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
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.textContaining('全部 ·'));
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final Finder capsule =
        find.byKey(const ValueKey<String>('node-template-capsule'));
    // 滚动卡行变高后列表初始 extent 估算可能未超
    // 视口，胶囊要等内列表滚动一次才出现
    // （node_template _canScroll 整合时应按条目数
    // 预判）；测试先滚内列表触发。
    for (int i = 0; i < 6 && capsule.evaluate().isEmpty; i++) {
      await tester.dragFrom(const Offset(195, 600), const Offset(0, -300));
      for (int k = 0; k < 5; k++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    expect(capsule, findsOneWidget);
    // Scroll the outer page (drag from the header, not the
    // template list) until the template box bottom — and
    // with it the capsule — clears the floating nav.
    final Rect navRect = tester.getRect(find.byType(BackdropFilter));
    for (int i = 0;
        i < 6 && tester.getRect(capsule).bottom > navRect.top - 8;
        i++) {
      await tester.dragFrom(const Offset(195, 140), const Offset(0, -300));
      for (int k = 0; k < 5; k++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    final Rect capsuleRect = tester.getRect(capsule);
    expect(
      capsuleRect.bottom,
      lessThanOrEqualTo(navRect.top - 8),
      reason: 'capsule $capsuleRect must sit fully above nav $navRect',
    );
    expect(capsuleRect.right, lessThanOrEqualTo(390 - AppSpacing.page + 0.5));
    expect(tester.takeException(), isNull);

    // Locate-current really hit-testable at its centre.
    final Finder locate =
        find.byKey(const ValueKey<String>('node-template-locate'));
    await tester.tapAt(tester.getRect(locate).center);
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    expect(capsule, findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    setup.engine.dispose();
    setup.app.dispose();
  });
}
