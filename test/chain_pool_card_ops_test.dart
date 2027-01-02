// 链池卡展开操作区：删除入口（确认+引用检查，被规则/兜底
// 引用拒绝并明示）、失败走向提醒卡、兜底跳过开关禁用
// （模型/编译器无此语义，不假开关）。代理页与首页同一口径。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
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

({AppController app, EngineController engine}) _setup({
  required bool referenced,
}) {
  final AppController app = AppController();
  app.state.manualNodes
      .addAll(<ProxyNode>[_node('n1', '节点甲'), _node('n2', '节点乙')]);
  app.state.activeProfile = RoutingProfile(
    id: 'p1',
    name: '测试场景',
    finalPoolId: referenced ? 'pool-chain' : 'pool-proxy',
    pools: <ExitPool>[
      ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
      ExitPool(
        id: 'pool-chain',
        name: '我的链',
        nodeIds: <String>['n1', 'n2'],
        chainNodeIds: <String>['n1', 'n2'],
      ),
    ],
    policies: <FlowPolicy>[
      if (referenced)
        FlowPolicy(
          id: 'pol-chain',
          name: '走链规则',
          flowClass: FlowClass(id: 'cls-1', name: '全部'),
          poolId: 'pool-proxy',
          fallbackPoolId: 'pool-chain',
        ),
    ],
  );
  return (app: app, engine: EngineController(app: app));
}

Future<void> _pumpProxy(
  WidgetTester tester,
  ({AppController app, EngineController engine}) setup,
) async {
  tester.view.physicalSize = const Size(390, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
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
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(find.textContaining('出口 ·'));
  await tester.pump(const Duration(milliseconds: 400));
  await tester.ensureVisible(find.text('我的链').first);
  await tester.tap(find.text('我的链').first);
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(() {
    for (final String name in <String>[
      'com.skylane.app/kernel',
      'com.skylane.app/kernel_events',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              MethodChannel(name), (MethodCall call) async => null);
    }
  });

  testWidgets('链池展开：提醒卡 + 禁用兜底跳过开关 + 删除入口；被规则引用拒绝明示',
      (WidgetTester tester) async {
    final setup = _setup(referenced: true);
    addTearDown(() {
      setup.engine.dispose();
      setup.app.dispose();
    });
    await _pumpProxy(tester, setup);

    expect(find.byKey(const ValueKey<String>('chain-pool-reminder-pool-chain')),
        findsOneWidget);
    expect(find.text('失败走向提醒'), findsOneWidget);
    expect(find.textContaining('不会跳过失效跳直达出口'), findsOneWidget);
    final Switch skipSwitch = tester.widget<Switch>(
        find.byKey(const ValueKey<String>('chain-skip-fallback-pool-chain')));
    expect(skipSwitch.value, isFalse);
    expect(skipSwitch.onChanged, isNull); // 禁用，不假开关
    expect(find.textContaining('开关禁用不假装生效'), findsOneWidget);

    final Finder delete =
        find.byKey(const ValueKey<String>('chain-pool-delete-pool-chain'));
    await tester.ensureVisible(delete);
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(delete);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('不能删除代理链「我的链」'), findsOneWidget);
    expect(find.textContaining('全局兜底（默认出口）仍指向它'), findsOneWidget);
    expect(find.textContaining('规则「走链规则」的失败兜底指向它'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(setup.engine.profile.poolById('pool-chain'), isNotNull);
  });

  testWidgets('链池无引用：确认后真删', (WidgetTester tester) async {
    final setup = _setup(referenced: false);
    addTearDown(() {
      setup.engine.dispose();
      setup.app.dispose();
    });
    await _pumpProxy(tester, setup);

    final Finder delete =
        find.byKey(const ValueKey<String>('chain-pool-delete-pool-chain'));
    await tester.ensureVisible(delete);
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(delete);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('删除代理链「我的链」？'), findsOneWidget);
    await tester.tap(find
        .byKey(const ValueKey<String>('chain-pool-delete-confirm-pool-chain')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(setup.engine.profile.poolById('pool-chain'), isNull);
    expect(find.textContaining('代理链「我的链」已删除'), findsOneWidget);
  });

  testWidgets('首页其它路线链池卡展开同样有删除/提醒/禁用开关', (WidgetTester tester) async {
    final setup = _setup(referenced: false);
    addTearDown(() {
      setup.engine.dispose();
      setup.app.dispose();
    });
    setup.app.setHomeCards(<String>[HomeCards.exit, HomeCards.otherRoutes]);
    setup.app.setHomeOtherRoutesCollapsed(false);
    setup.engine.setNodes(setup.app.state.manualNodes);
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: DashboardPage(
            engine: setup.engine,
            controller: setup.app,
            exits: <ExitNode>[
              for (final ProxyNode n in setup.app.state.manualNodes)
                exitNodeOf(n, sourceName: '手动添加'),
            ],
            selectedExit: exitNodeOf(_node('n1', '节点甲'), sourceName: '手动添加'),
            onToggleConnection: () async {},
            onExitSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final Finder chainCard =
        find.byKey(const ValueKey<String>('exit-route-pool-pool-chain'));
    expect(chainCard, findsOneWidget);
    await tester.ensureVisible(
        find.descendant(of: chainCard, matching: find.bySemanticsLabel('展开')));
    await tester.tap(
        find.descendant(of: chainCard, matching: find.bySemanticsLabel('展开')));
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey<String>('chain-pool-reminder-pool-chain')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('chain-pool-delete-pool-chain')),
        findsOneWidget);
    final Switch skipSwitch = tester.widget<Switch>(
        find.byKey(const ValueKey<String>('chain-skip-fallback-pool-chain')));
    expect(skipSwitch.onChanged, isNull);
    expect(tester.takeException(), isNull);
  });
}
