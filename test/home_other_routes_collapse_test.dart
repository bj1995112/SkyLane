// 首页「其他路线」折叠开关：默认折叠，点标题行展开；收起后只留
// 展开行（显示池数），再点展开恢复；状态经 StoredState 持久
// 记住，不进设置页。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';

ProxyNode _node(String id, String name, String region) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-0000-0000-00000000000$id',
      region: region,
    );

void main() {
  test('collapsed state persists via StoredState, default collapsed', () {
    expect(StoredState().homeOtherRoutesCollapsed, isTrue);
    expect(StoredState.fromJson(<String, dynamic>{}).homeOtherRoutesCollapsed,
        isTrue);
    final StoredState folded = StoredState(homeOtherRoutesCollapsed: true);
    expect(folded.toJson()['homeOtherRoutesCollapsed'], isTrue);
    expect(
      StoredState.fromJson(folded.toJson()).homeOtherRoutesCollapsed,
      isTrue,
    );
    // Explicit expanded is remembered; garbage falls back to collapsed.
    final StoredState expanded = StoredState(homeOtherRoutesCollapsed: false);
    expect(expanded.toJson()['homeOtherRoutesCollapsed'], isFalse);
    expect(
      StoredState.fromJson(expanded.toJson()).homeOtherRoutesCollapsed,
      isFalse,
    );
    expect(
      StoredState.fromJson(
        <String, dynamic>{'homeOtherRoutesCollapsed': 'yes'},
      ).homeOtherRoutesCollapsed,
      isTrue,
    );
  });

  testWidgets('其他路线：默认折叠，展开后记住，收起只留展开行+池数', (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('1', '香港 01', 'HK'),
      _node('2', '日本 01', 'JP'),
    ];
    controller.setHomeCards(<String>[HomeCards.exit, HomeCards.otherRoutes]);
    engine.applyProfile(
      engine.profile.copyWith(
        finalPoolId: 'pool-proxy',
        finalDirect: false,
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true),
          ExitPool(id: 'pool-stream', name: '流媒体池', includeAll: true),
          ExitPool(id: 'pool-idle', name: '闲置池', includeAll: true),
        ],
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'pol-direct',
            name: '直连规则',
            flowClass: FlowClass(id: 'cls-direct', name: '直连'),
            action: const FlowAction.direct(),
          ),
        ],
      ),
    );
    // Seed engine nodes last (controller writes sync from the
    // empty data layer in this harness).
    engine.setNodes(nodes);

    tester.view.physicalSize = const Size(720, 6400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: DashboardPage(
            engine: engine,
            controller: controller,
            exits: <ExitNode>[
              for (final ProxyNode node in nodes)
                exitNodeOf(node, sourceName: '测试订阅'),
            ],
            selectedExit: exitNodeOf(nodes.first, sourceName: '测试订阅'),
            onToggleConnection: () async {},
            onExitSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);

    const ValueKey<String> toggle = ValueKey<String>('home-other-routes-fold');
    // 默认折叠：只留展开行（标题+池数+展开），池卡不显示。
    expect(controller.homeOtherRoutesCollapsed, isTrue);
    expect(find.text('其他路线'), findsOneWidget);
    // 摘要只数路线（池/规则指定/直连），直连不被截掉；
    // 专属/共用是展开后各池徽标明细。
    expect(find.text('2 个池 · 直连'), findsOneWidget);
    expect(find.descendant(of: find.byKey(toggle), matching: find.text('展开')),
        findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('home-other-routes-speed-refresh')),
        findsOneWidget);
    // 一个功能只叫「测速」，不拼「测速刷新」；小文字按钮。
    expect(find.text('测速刷新'), findsNothing);
    expect(
        find.descendant(
            of: find.byKey(
                const ValueKey<String>('home-other-routes-speed-refresh')),
            matching: find.text('测速')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
        findsNothing);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-idle')),
        findsNothing);

    // 点标题行展开：两张其他路线池卡出现，状态记住展开。
    await tester.ensureVisible(find.byKey(toggle));
    await tester.tap(find.byKey(toggle));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(controller.homeOtherRoutesCollapsed, isFalse);
    expect(find.text('其他路线'), findsOneWidget);
    expect(find.text('2 个池 · 直连'), findsNothing);
    expect(find.descendant(of: find.byKey(toggle), matching: find.text('收起')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-idle')),
        findsOneWidget);
    expect(find.text('测速刷新'), findsNothing);
    final Size speedSize = tester.getSize(
        find.byKey(const ValueKey<String>('home-other-routes-speed-refresh')));
    expect(speedSize.height, lessThanOrEqualTo(44));

    // 再点收起：只留展开行，状态回到折叠。
    await tester.tap(find.byKey(toggle));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(controller.homeOtherRoutesCollapsed, isTrue);
    expect(find.descendant(of: find.byKey(toggle), matching: find.text('展开')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
        findsNothing);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-idle')),
        findsNothing);
  });

  testWidgets('已展开状态进首页直接展开', (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final List<ProxyNode> nodes = <ProxyNode>[_node('1', '香港 01', 'HK')];
    controller.setHomeCards(<String>[HomeCards.exit, HomeCards.otherRoutes]);
    controller.setHomeOtherRoutesCollapsed(false);
    engine.applyProfile(
      engine.profile.copyWith(
        finalPoolId: 'pool-proxy',
        finalDirect: false,
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true),
          ExitPool(id: 'pool-stream', name: '流媒体池', includeAll: true),
        ],
        policies: const <FlowPolicy>[],
      ),
    );
    engine.setNodes(nodes);

    tester.view.physicalSize = const Size(720, 6400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: DashboardPage(
            engine: engine,
            controller: controller,
            exits: <ExitNode>[
              exitNodeOf(nodes.first, sourceName: '测试订阅'),
            ],
            selectedExit: exitNodeOf(nodes.first, sourceName: '测试订阅'),
            onToggleConnection: () async {},
            onExitSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('其他路线'), findsOneWidget);
    expect(find.text('1 个池'), findsNothing);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey<String>('home-other-routes-fold')),
            matching: find.text('收起')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
        findsOneWidget);
  });
}
