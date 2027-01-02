// Shared pool expansion panel parity: 代理 → 分组 and
// 策略 → 出口池 expand into the exact same panel (mode segmented
// + 高级故障转移/负载均衡， 编辑出口池/测速本池 capsules, enable
// switch, member search/sort/favorite/rich rows/paging), writing
// to the same engine pool. No 更多 drawer, no delete capsule.
// v2: the rule binds its own dedicated pool （兜底代理， cloned
// from the Proxy template); both surfaces expand that
// dedicated pool, and panel writes never touch the template.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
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

({AppController app, EngineController engine}) _setup({int nodeCount = 3}) {
  final AppController app = AppController();
  app.state.manualNodes.addAll(<ProxyNode>[
    for (int i = 1; i <= nodeCount; i++)
      _node('n$i', '节点 ${i.toString().padLeft(2, '0')}', i.isOdd ? 'HK' : 'JP'),
  ]);
  for (int i = 1; i <= nodeCount; i++) {
    app.state.nodeLatencies['n$i'] =
        NodeLatency(latencyMs: 40 + i, checkedAt: DateTime(2026, 12, 1));
  }
  app.state.activeProfile = RoutingProfile(
    id: 'p1',
    name: '测试场景',
    pools: <ExitPool>[
      ExitPool(
        id: 'pool-main',
        name: 'Proxy',
        nodeIds: <String>[for (int i = 1; i <= nodeCount; i++) 'n$i'],
        selectedNodeId: 'n1',
      ),
    ],
    policies: <FlowPolicy>[
      FlowPolicy(
        id: 'pol-1',
        name: '兜底代理',
        flowClass: FlowClass(id: 'cls-1', name: '全部'),
        poolId: 'pool-main',
      ),
    ],
  );
  return (app: app, engine: EngineController(app: app));
}

void _expectSharedPanel({required bool embedded}) {
  // Mode control: five modes in one row + numeric note.
  expect(find.text('自动'), findsWidgets);
  expect(find.text('智能'), findsOneWidget);
  expect(find.text('手动'), findsOneWidget);
  expect(find.text('高级：'), findsNothing);
  expect(find.textContaining('每 15 分钟'), findsOneWidget);
  expect(find.text('故障转移'), findsOneWidget);
  expect(find.text('负载均衡'), findsOneWidget);
  // Actions: embedded in a standard card （策略）, edit / speed
  // live in the card bottom bar （编辑出口池 + 测速， folded and
  // expanded) and the panel repeats neither; standalone
  // （代理， until it adopts the embedded panel) the capsules
  // stay in the panel. Delete / 更多 drawer are gone either way.
  expect(find.text('编辑出口池'), findsWidgets);
  expect(find.text('测速本池'), embedded ? findsNothing : findsOneWidget);
  if (embedded) {
    expect(find.text('测速'), findsWidgets);
    // Summary already names the current node: no banner repeat.
    expect(find.text('本池当前节点'), findsNothing);
  }
  expect(find.text('启用策略'), findsOneWidget);
  // Node rows carry the written 「更多」 button (定版:
  // 汉字不用 ⋯); no 更多 drawer capsule.
  expect(find.text('更多'), findsWidgets);
  expect(find.byIcon(Icons.more_horiz), findsNothing);
  expect(find.text('删除出口池'), findsNothing);
  expect(find.text('编辑成员'), findsNothing);
  // Members: health line, search, sort, favorite pinning, rich rows.
  expect(find.textContaining('池内节点 · 健康'),
      embedded ? findsNothing : findsOneWidget);
  if (embedded) expect(find.text('池内节点'), findsOneWidget);
  expect(find.text('搜索池内节点'), findsOneWidget);
  // Sort collapsed into a summary capsule; 收藏置顶 inline text
  // is gone (drawer footer explains it), 定位当前 stays visible.
  expect(find.text('延迟 ★'), findsOneWidget);
  expect(find.text('名称'), findsNothing);
  expect(find.text('地区'), findsNothing);
  expect(find.text('收藏置顶'), findsNothing);
  expect(find.text('定位当前'), findsOneWidget);
  expect(find.text('节点 02'), findsOneWidget);
  expect(find.text('42 ms'), findsOneWidget);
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

  testWidgets('strategy pool expands into the shared panel',
      (WidgetTester tester) async {
    final setup = _setup();
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: StrategyPage(
          engine: setup.engine,
          controller: setup.app,
          initialSubPage: '出口池',
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    // Expand the rule's dedicated pool （兜底代理）, not the
    // Proxy template it was cloned from.
    final String dedicatedId = setup.engine.profile.policies.single.poolId!;
    expect(dedicatedId, isNot('pool-main'));
    await tester.ensureVisible(find.text('兜底代理'));
    await tester.tap(find.text('兜底代理'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    _expectSharedPanel(embedded: true);

    // Failover segment writes through to the dedicated pool
    // in place; the template pool is untouched.
    await tester.ensureVisible(find.text('故障转移'));
    await tester.tap(find.text('故障转移'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(setup.engine.profile.poolById(dedicatedId)!.selectorType,
        SelectorType.failover);
    expect(setup.engine.profile.poolById('pool-main')!.selectorType,
        SelectorType.auto);
    expect(find.textContaining('故障转移：每 2 分钟'), findsOneWidget);

    // Tapping a member pins it manually; restore returns to the
    // remembered advanced mode.
    await tester.ensureVisible(find.text('节点 02'));
    await tester.tap(find.text('节点 02'));
    await tester.pump(const Duration(milliseconds: 300));
    ExitPool pool = setup.engine.profile.poolById(dedicatedId)!;
    expect(pool.selectorType, SelectorType.manual);
    expect(pool.selectedNodeId, 'n2');
    expect(setup.engine.profile.poolById('pool-main')!.selectedNodeId, 'n1');
    expect(find.text('恢复故障转移'), findsWidgets);
    await tester.ensureVisible(find.text('恢复故障转移').first);
    await tester.tap(find.text('恢复故障转移').first);
    await tester.pump(const Duration(milliseconds: 300));
    pool = setup.engine.profile.poolById(dedicatedId)!;
    expect(pool.selectorType, SelectorType.failover);

    // Search filters members.
    await tester.ensureVisible(find.byType(TextField).first);
    await tester.enterText(find.byType(TextField).first, '节点 03');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('节点 03'), findsWidgets); // row + search field
    expect(find.text('节点 02'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('proxy group expands into the same shared panel',
      (WidgetTester tester) async {
    final setup = _setup();
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: SubscriptionsPage(
          controller: setup.app,
          engine: setup.engine,
          askImportScope: true,
          onAskImportScopeChanged: (_) {},
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    // v2: template Proxy + the rule's dedicated pool = 2
    // groups; the dedicated pool folds into 规则专属池.
    final String dedicatedId = setup.engine.profile.policies.single.poolId!;
    await tester.tap(find.text('出口 · 2'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('兜底代理'));
    await tester.tap(find.text('兜底代理'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    _expectSharedPanel(embedded: true);

    // Favorite scope sheet is reachable from the panel star.
    await tester.ensureVisible(find.byIcon(Icons.star_border).first);
    await tester.tap(find.byIcon(Icons.star_border).first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('收藏作用域'), findsOneWidget);
    final Finder poolTile = find.ancestor(
      of: find.textContaining('仅本池收藏'),
      matching: find.byType(ListTile),
    );
    await tester.ensureVisible(poolTile);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(poolTile);
    await tester.pump(const Duration(milliseconds: 300));
    expect(setup.app.isPoolFavoriteNode(dedicatedId, 'n1'), isTrue);
    await tester.tap(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 300));
    // 收藏状态只看星标（实心），不再叠本池收藏芯片。
    expect(find.text('本池收藏'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('node-favorite-n1')),
        matching: find.byIcon(Icons.star),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('strategy pool members page instead of flat-listing all',
      (WidgetTester tester) async {
    final setup = _setup(nodeCount: 65);
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: StrategyPage(
          engine: setup.engine,
          controller: setup.app,
          initialSubPage: '出口池',
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.ensureVisible(find.text('兜底代理'));
    await tester.tap(find.text('兜底代理'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('显示更多（已显示 60 / 65）'), findsOneWidget);
    expect(find.text('节点 65'), findsNothing);
  });
}
