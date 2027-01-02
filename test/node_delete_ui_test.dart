// 全部节点删节点 A+B 页面级：批量管理勾选不设当前出口、
// 确认框列引用、订阅节点进已删除名单并可恢复。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
      region: 'HK',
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

  testWidgets('批量管理：点卡只勾选不设当前，确认删除后已删除可恢复', (WidgetTester tester) async {
    final AppController app = AppController();
    app.state.subscriptions.add(Subscription(
      id: 'sub-1',
      name: '订阅甲',
      url: 'https://example.com/sub',
      nodes: <ProxyNode>[_node('s1', '订阅节点甲'), _node('s2', '订阅节点乙')],
    ));
    app.state.manualNodes.add(_node('m1', '手动节点甲'));
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试场景',
      finalPoolId: 'pool-proxy',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-proxy',
          name: '兜底池',
          nodeIds: <String>['s1', 's2', 'm1'],
          selectorType: SelectorType.manual,
          selectedNodeId: 's2',
        ),
      ],
    );
    final EngineController engine = EngineController(app: app);
    addTearDown(() {
      engine.dispose();
      app.dispose();
    });
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SubscriptionsPage(
            controller: app,
            engine: engine,
            askImportScope: false,
            onAskImportScopeChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.textContaining('全部 ·'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('批量管理'), findsOneWidget);
    expect(find.text('已删除 0'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);

    // Enter batch mode and tap a card: checks only, the
    // current exit （订阅节点乙） must not move.
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('all-nodes-batch-delete')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('all-nodes-batch-delete')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(Checkbox), findsWidgets);
    await tester.ensureVisible(find.text('订阅节点甲').first);
    await tester.tap(find.text('订阅节点甲').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      app.state.activeProfile!.pools.single.selectedNodeId,
      's2',
      reason: '批量态点卡绝不能设当前出口',
    );
    expect(find.textContaining('已勾选 1 个'), findsWidgets);
    expect(find.textContaining('订阅 1 进已删除名单'), findsOneWidget);

    // Confirm dialog lists the pool reference, then deletes.
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('all-nodes-batch-confirm')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('all-nodes-batch-confirm')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.byKey(const ValueKey<String>('node-delete-confirm')),
      findsOneWidget,
    );
    expect(find.textContaining('进「已删除」名单'), findsOneWidget);
    expect(find.textContaining('兜底池'), findsWidgets);
    await tester.tap(
      find.byKey(const ValueKey<String>('node-delete-confirm-ok')),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(app.isNodeDeleted('s1'), isTrue);
    expect(app.visibleNodes.map((ProxyNode n) => n.id), isNot(contains('s1')));
    expect(
        app.state.activeProfile!.pools.single.nodeIds, isNot(contains('s1')));
    expect(app.state.activeProfile!.pools.single.selectedNodeId, 's2');

    // Deleted list restores it back.
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('all-nodes-deleted')),
    );
    await tester.tap(find.byKey(const ValueKey<String>('all-nodes-deleted')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.byKey(const ValueKey<String>('all-nodes-deleted-list')),
      findsOneWidget,
    );
    expect(find.text('订阅节点甲'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('all-nodes-restore-s1')),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(app.isNodeDeleted('s1'), isFalse);
    expect(app.visibleNodes.map((ProxyNode n) => n.id), contains('s1'));
    expect(tester.takeException(), isNull);
  });
}
