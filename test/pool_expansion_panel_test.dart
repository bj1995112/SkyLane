// Shared pool expansion panel parity: 代理 → 分组 and
// 策略 → 出口池 expand into the exact same panel (mode segmented
// + 故障转移/负载均衡， 编辑出口池/测速本池， enable switch,
// information + edit-entry note — no member list: no search /
// sort / locate / paging / tap-to-pin; 选节点走编辑出口池）,
// writing to the same engine pool. No delete capsule.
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
  // 一行五档 at real card width (390 page): all five mode
  // labels share one row, none folded to a second line.
  final Element autoElement = find.text('智能').evaluate().single;
  final RenderBox autoBox = autoElement.renderObject! as RenderBox;
  final double rowY = autoBox.localToGlobal(Offset.zero).dy;
  for (final String label in <String>['手动', '故障转移', '负载均衡']) {
    final RenderBox box =
        find.text(label).evaluate().single.renderObject! as RenderBox;
    expect((box.localToGlobal(Offset.zero).dy - rowY).abs(), lessThan(2),
        reason: '$label on the same row as 智能');
    expect(box.size.height, lessThan(24), reason: '$label not folded');
  }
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
  expect(find.text('编辑'), findsWidgets);
  expect(find.text('测速本池'), embedded ? findsNothing : findsOneWidget);
  if (embedded) {
    expect(find.text('测速'), findsWidgets);
    // Summary already names the current node: no banner repeat.
    expect(find.text('本池当前节点'), findsNothing);
  }
  expect(find.text('引用本池的规则参与匹配'), findsOneWidget);
  expect(find.byIcon(Icons.more_horiz), findsNothing);
  expect(find.text('删除出口池'), findsNothing);
  expect(find.text('编辑成员'), findsNothing);
  // No member list in the expansion （定版）: no search, no
  // sort capsule, no locate, no member rows. Information +
  // the edit-entry note instead; choosing nodes goes
  // through 编辑出口池.
  expect(find.text('池内节点'), findsNothing);
  expect(find.textContaining('池内节点 · 健康'), findsNothing);
  expect(find.text('搜索池内节点'), findsNothing);
  expect(find.text('延迟 ★'), findsNothing);
  expect(find.text('收藏置顶'), findsNothing);
  expect(find.text('定位当前'), findsNothing);
  expect(find.text('节点 02'), findsNothing);
  expect(find.textContaining('实际走向：本机 →'), findsOneWidget);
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

    // The 手动 segment pins the current exit as-is (changing
    // which node is pinned goes through 编辑出口池）; restore
    // returns to the remembered advanced mode.
    await tester.ensureVisible(find.text('手动'));
    await tester.tap(find.text('手动'));
    await tester.pump(const Duration(milliseconds: 300));
    ExitPool pool = setup.engine.profile.poolById(dedicatedId)!;
    expect(pool.selectorType, SelectorType.manual);
    expect(pool.selectedNodeId, 'n1');
    expect(setup.engine.profile.poolById('pool-main')!.selectedNodeId, 'n1');
    // 手动说明与故障切换状态合并一句，不再单列状态行；
    // 恢复按钮保留。
    expect(
      find.text('手动固定，不定期测速；确认故障才换同池可用节点（故障切换已开启）。'),
      findsOneWidget,
    );
    expect(find.textContaining('手动故障切换：'), findsNothing);
    expect(find.text('恢复故障转移'), findsWidgets);
    await tester.ensureVisible(find.text('恢复故障转移').first);
    await tester.tap(find.text('恢复故障转移').first);
    await tester.pump(const Duration(milliseconds: 300));
    pool = setup.engine.profile.poolById(dedicatedId)!;
    expect(pool.selectorType, SelectorType.failover);
    expect(find.text('搜索池内节点'), findsNothing);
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
    await tester.tap(find.text('出口 · 2'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('兜底代理'));
    await tester.tap(find.text('兜底代理'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    _expectSharedPanel(embedded: true);

    // Choosing nodes goes through 编辑出口池: the editor
    // sheet (NodeTemplate edit) is where members are listed
    // and picked; the expansion itself lists none.
    await tester.ensureVisible(find.text('编辑').first);
    await tester.tap(find.text('编辑').first);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('节点 02'), findsWidgets);
    expect(find.text('保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('strategy pool with many members lists none in expansion',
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
    // No paging, no member rows however large the pool; the
    // summary still states the member count.
    expect(find.textContaining('显示更多'), findsNothing);
    expect(find.text('节点 65'), findsNothing);
    expect(find.text('搜索池内节点'), findsNothing);
    expect(find.textContaining('65节点'), findsWidgets);
  });
}
