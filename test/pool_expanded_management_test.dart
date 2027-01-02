// 出口池展开优化（滚动卡规则第 7 节）：池设置一区（影响范围
// 置顶、实际走向一条、引用规则部分启用写清且拨动可撤销、
// 显示在首页并入）、引用与管理共用组件（使用本池的规则展开
// 后每行直接剥离专属）、链式关闭可撤销。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/widgets/pool_expansion_panel.dart';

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
    for (final String name in <String>[
      'com.skylane.app/kernel',
      'com.skylane.app/kernel_events',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              MethodChannel(name), (MethodCall call) async => null);
    }
  });

  testWidgets('池设置 + 引用与管理：部分启用、拨动撤销、剥离直达、链关闭撤销', (WidgetTester tester) async {
    final AppController app = AppController();
    app.state.manualNodes
        .addAll(<ProxyNode>[_node('n1', '节点甲'), _node('n2', '节点乙')]);
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试场景',
      finalPoolId: 'pool-main',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-main',
          name: '共用池',
          nodeIds: const <String>['n1', 'n2'],
          selectedNodeId: 'n1',
          frontChainHops: const <ChainHop>[ChainHop.node('n2')],
        ),
      ],
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol-1',
          name: '规则一',
          flowClass: FlowClass(id: 'cls-1', name: '全部'),
          poolId: 'pool-main',
          sharedExit: true,
        ),
        FlowPolicy(
          id: 'pol-2',
          name: '规则二',
          enabled: false,
          flowClass: FlowClass(id: 'cls-2', name: '全部'),
          poolId: 'pool-main',
          sharedExit: true,
        ),
      ],
    );
    final EngineController engine = EngineController(app: app);
    addTearDown(() {
      engine.dispose();
      app.dispose();
    });
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                PoolExpansionPanel(
                  embeddedInStandardCard: true,
                  group: const ExitGroup(
                    id: 'pool-main',
                    name: '共用池',
                    purpose: '出口池',
                    mode: '自动最优',
                    candidateIds: <String>['n1', 'n2'],
                    selectedExitId: 'n1',
                    ruleCount: 2,
                    description: '',
                    policiesEnabled: true,
                  ),
                  nodes: const <ExitNode>[],
                  isPool: true,
                  connected: false,
                  controller: app,
                  engine: engine,
                ),
                PoolExpandedManagement(poolId: 'pool-main', engine: engine),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 影响范围置顶说一次；开链只留链路径一条走向。
    expect(find.textContaining('共用出口：这里的修改会影响引用它的 2 条规则'), findsOneWidget);
    expect(find.textContaining('实际走向：'), findsNothing);
    expect(find.textContaining('第1跳'), findsOneWidget);
    // 部分启用写清，显示在首页并入池设置。
    expect(find.text('引用本池的规则参与匹配'), findsOneWidget);
    expect(find.textContaining('已启用 1/2 · 部分启用'), findsOneWidget);
    expect(find.text('显示在首页'), findsOneWidget);
    expect(find.text('仅控制首页其他路线显示，不影响默认卡。'), findsOneWidget);
    // 链式说明不再重复影响范围短语（区顶已说一次）。
    expect(find.text('开后流量先经各跳再到本池，关时本池直连拨号。'), findsOneWidget);
    expect(find.text('启用策略'), findsNothing);

    // 拨动全部关闭，撤销恢复混合状态。
    await tester
        .tap(find.byKey(const ValueKey<String>('pool-panel-policies-enabled')));
    await tester.pumpAndSettle();
    expect(engine.profile.policies.every((FlowPolicy p) => !p.enabled), isTrue);
    await tester.tap(find.text('撤销'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
        engine.profile.policies
            .firstWhere((FlowPolicy p) => p.id == 'pol-1')
            .enabled,
        isTrue);
    expect(
        engine.profile.policies
            .firstWhere((FlowPolicy p) => p.id == 'pol-2')
            .enabled,
        isFalse);

    // 使用本池的规则展开后每行直接剥离专属。
    await tester
        .tap(find.byKey(const ValueKey<String>('shared-rules-pool-main')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('规则一 · 已启用'), findsOneWidget);
    expect(find.text('剥离专属'), findsNWidgets(2));

    // 链式关闭可撤销恢复跳。
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('pool-panel-front-chain-switch')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(
        find.byKey(const ValueKey<String>('pool-panel-front-chain-switch')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(engine.profile.poolById('pool-main')!.frontChainHops, isEmpty);
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(engine.profile.poolById('pool-main')!.frontChainHops, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
