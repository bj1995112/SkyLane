// 节点模板定版（本路）：
// - 出口池展开信息→内容→操作（内容只留信息）；编辑/测速走槽位，
//   折叠展开同一批。
// - 池保存反馈报成员数变化（如 45→12），没变化说原因，并按
//   自动加入新节点开关状态说明（开保存条件未来自动进，关只
//   保存当前勾选）。
// - 全部节点直接套 NodeTemplate browse：保留测速+改测速
//   链接，当前选中=兜底池出口，筛选收纳已选 × 标签，收藏
//   本组内置顶，悬浮定位/跳底胶囊在模板内（短列表隐藏），
//   卡头摘要只留节点总数/当前，走向一行说明。
// - 删改单节点入口（手动选一个就是单节点），保留改专属/改共用；
//   链换节点共用 NodePickerList 不另造。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';
import 'package:skylane/ui/widgets/node_picker.dart';
import 'package:skylane/ui/widgets/pool_card.dart';
import 'package:skylane/ui/widgets/pool_expansion_panel.dart';
import 'package:skylane/ui/widgets/proxy_card_standard.dart';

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

  group('poolSaveMemberPhrase', () {
    test('成员变化报 45→12，开关开保存条件未来自动进', () {
      final String phrase = poolSaveMemberPhrase(
        beforeIds: <String>{for (int i = 0; i < 45; i++) 'n$i'},
        afterIds: <String>{for (int i = 0; i < 12; i++) 'n$i'},
        dynamic: true,
      );
      expect(phrase, contains('成员 45→12 个'));
      expect(phrase, contains('自动加入新节点已开'));
      expect(phrase, contains('保存筛选条件'));
      expect(phrase, contains('以后自动加入'));
    });

    test('开关关只保存当前勾选；没变化说原因', () {
      final String same = poolSaveMemberPhrase(
        beforeIds: <String>{'a', 'b'},
        afterIds: <String>{'a', 'b'},
        dynamic: false,
      );
      expect(same, contains('成员数未变（2 个）'));
      expect(same, contains('本次未增减成员'));
      expect(same, contains('自动加入新节点已关'));
      expect(same, contains('只保存当前勾选'));

      final String swapped = poolSaveMemberPhrase(
        beforeIds: <String>{'a', 'b'},
        afterIds: <String>{'a', 'c'},
        dynamic: false,
        beforeDynamic: true,
      );
      expect(swapped, contains('增减相抵'));
      expect(swapped, contains('已关闭自动加入新节点'));
    });

    test('新建报成员数与开关状态', () {
      final String phrase = poolSaveMemberPhrase(
        beforeIds: null,
        afterIds: <String>{'a'},
        dynamic: true,
      );
      expect(phrase, contains('成员 1 个（新建）'));
      expect(phrase, contains('自动加入新节点已开'));
    });
  });

  testWidgets('PoolStandardCard 展开三段信息/池设置/引用与管理，槽位操作折叠展开同一批',
      (WidgetTester tester) async {
    Widget card(bool expanded) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Builder(
                builder: (BuildContext context) => PoolStandardCard(
                  kind: ProxyCardKind.pool,
                  id: 'pool-a',
                  fields: PoolCardFields.forPool(
                    context,
                    pool: ExitPool(id: 'pool-a', name: '流媒体池'),
                    currentName: '日本 01',
                    memberCount: 45,
                    healthyCount: 40,
                    profile: RoutingProfile(
                      id: 'p1',
                      name: '测试',
                      pools: <ExitPool>[ExitPool(id: 'pool-a', name: '流媒体池')],
                    ),
                    timingLine: '08:00 已测',
                    regionCode: 'JP',
                    latencyText: '60 ms',
                    latencyColor: Colors.green,
                  ),
                  expanded: expanded,
                  onToggle: () {},
                  primaryAction: ProxyCardPrimaryAction(
                    label: '测速',
                    onTap: () {},
                  ),
                  extraActions: <Widget>[
                    PoolBottomAction(
                      label: '编辑',
                      onTap: () {},
                    ),
                  ],
                  content: const Text('成员列表'),
                  actions: const Text('重命名改共用区'),
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(card(false));
    await tester.pump(const Duration(milliseconds: 300));
    // 折叠：编辑（只文字）/测速在模板槽位，池设置/引用与管理段不出现。
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('测速'), findsOneWidget);
    expect(find.text('成员列表'), findsNothing);

    await tester.pumpWidget(card(true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    final double infoY = tester
        .getTopLeft(
            find.byKey(const ValueKey<String>('pool-card-section-pool-a-信息')))
        .dy;
    final double opsY = tester
        .getTopLeft(find
            .byKey(const ValueKey<String>('pool-card-section-pool-a-引用与管理')))
        .dy;
    final double contentY = tester
        .getTopLeft(
            find.byKey(const ValueKey<String>('pool-card-section-pool-a-池设置')))
        .dy;
    // 滚动卡展开：信息 → 池设置（只信息）→ 引用与管理；
    // 编辑/测速走模板槽位参与下区横排（不藏
    // 更多、不上移引用与管理段），各只出现一次，编辑无笔图标。
    expect(infoY, lessThan(contentY));
    expect(contentY, lessThan(opsY));
    expect(find.text('编辑'), findsOneWidget);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    expect(find.text('测速'), findsOneWidget);
    expect(find.text('重命名改共用区'), findsOneWidget);
  });

  test('删改单节点入口，链换节点共用模板', () {
    final String source =
        File('lib/ui/pages/subscriptions_page.dart').readAsStringSync();
    expect(source, isNot(contains('剥离单一')));
    expect(source, isNot(contains('detach-single')));
    expect(source, contains('换节点点操作段「换节点」；改成池出口点「改专属 / 改共用」。'));
    expect(source, contains("'改专属'"));
    expect(source, contains("'改共用'"));
    // 链新编辑器（今晚定版）：subscriptions 不再内嵌链编辑，
    // 改走共用 ChainHopsEditor；链换节点在编辑器内走统一
    // NodePickerList（NodeTemplate single 的兼容壳），
    // 不另造选节点 UI。
    expect(source, contains('ChainHopsEditor('));
    expect(source, contains('NodePickerList('));
    final String chainSource =
        File('lib/ui/widgets/chain_hops_editor.dart').readAsStringSync();
    expect(chainSource, contains('NodePickerList('));
    final String pickerSource =
        File('lib/ui/widgets/node_picker.dart').readAsStringSync();
    expect(pickerSource, contains('NodeTemplateMode.single'));
  });

  testWidgets('全部节点 NodeTemplate browse：测速/已选标签×/收藏置顶/短列表无胶囊',
      (WidgetTester tester) async {
    final AppController app = AppController();
    app.state.manualNodes.addAll(<ProxyNode>[
      _node('n1', '节点甲'),
      _node('n2', '节点乙'),
      _node('n3', '节点丙'),
    ]);
    for (final String id in <String>['n1', 'n2', 'n3']) {
      app.state.nodeLatencies[id] =
          NodeLatency(latencyMs: 50, checkedAt: DateTime(2026, 12, 1));
    }
    // 收藏节点丙：排序同层时置顶到最前。
    app.state.favoriteNodeIds.add('n3');
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试场景',
      finalPoolId: 'pool-proxy',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-proxy',
          name: '兜底池',
          nodeIds: <String>['n1', 'n2', 'n3'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'n2',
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
    expect(tester.takeException(), isNull);

    // 展开外壳操作一排：测速 + 改测速链接第一屏可见，
    // 模板无探针行，无池属性/勾选框。
    expect(find.byKey(const ValueKey<String>('all-nodes-speed-test')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('node-template-probe')),
        findsNothing);
    expect(find.text('测速'), findsOneWidget);
    expect(find.text('改测速链接'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    // 当前选中=兜底池出口（节点乙），走向一行不重复状态。
    expect(find.text('当前选中'), findsOneWidget);
    expect(find.textContaining('当前是兜底池（默认出口）的出口'), findsOneWidget);
    // 卡头摘要：节点总数/当前。
    expect(find.textContaining('节点 3 个'), findsWidgets);
    // 收藏本组内置顶：节点丙在节点甲上方。
    expect(tester.getTopLeft(find.text('节点丙').first).dy,
        lessThan(tester.getTopLeft(find.text('节点甲').first).dy));
    // 短列表不可滚：模板悬浮胶囊整体隐藏。
    expect(find.byKey(const ValueKey<String>('node-template-capsule')),
        findsNothing);

    // 改测速链接 sheet：同一 ProbeUrlField + 测通并保存/恢复默认。
    await tester.ensureVisible(find.text('改测速链接'));
    await tester.tap(find.text('改测速链接'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('all-probe-url-field')),
        findsOneWidget);
    expect(find.text('测通并保存'), findsOneWidget);
    expect(find.text('恢复默认'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('all-probe-url-field')),
        findsNothing);

    // 模板筛选收纳：展开筛选选收藏，收起后已选标签带 ×，
    // 点 × 单独清除该条件。
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-filter-toggle')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.ensureVisible(find
        .byKey(const ValueKey<String>('node-template-chip-scope-favorite')));
    await tester.tap(find
        .byKey(const ValueKey<String>('node-template-chip-scope-favorite')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-filter-toggle')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('node-template-tag-scope')),
        findsOneWidget);
    expect(find.textContaining('显示范围·收藏'), findsOneWidget);
    // 只剩收藏的节点丙（组头计数 1 个）。
    expect(find.text('节点丙'), findsWidgets);
    expect(find.text('节点甲'), findsNothing);
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-tag-scope')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('node-template-tag-scope')),
        findsNothing);
    expect(find.text('节点甲'), findsWidgets);
  });

  testWidgets('全部节点长列表：模板胶囊定位/跳底，懒建行', (WidgetTester tester) async {
    final AppController app = AppController();
    app.state.manualNodes.addAll(<ProxyNode>[
      for (int i = 1; i <= 30; i++) _node('n$i', '节点$i'),
    ]);
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试场景',
      finalPoolId: 'pool-proxy',
      pools: <ExitPool>[
        ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
      ],
    );
    final EngineController engine = EngineController(app: app);
    addTearDown(() {
      engine.dispose();
      app.dispose();
    });
    tester.view.physicalSize = const Size(390, 1200);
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
    // Card expand animation + template capsule scroll-state
    // settle over several frames (one big pump is one frame).
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey<String>('node-template-capsule')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('node-template-locate')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('node-template-scroll-end')),
        findsOneWidget);
    // 懒建：30 个节点只建视口附近行，末行不在树里。
    expect(find.text('节点9'), findsNothing);
    // 跳到底部真滚动到底行，再回顶部。滚动卡行
    // 变高后 extent 估算分段收敛，可能要连跳几次
    // （node_template 跳底整合时应循环 jumpTo）。
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-scroll-end')));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    for (int attempt = 0;
        attempt < 12 && find.text('节点9').evaluate().isEmpty;
        attempt++) {
      await tester.dragFrom(const Offset(195, 800), const Offset(0, -600));
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    expect(tester.takeException(), isNull);
    expect(find.text('节点9'), findsWidgets);
    await tester
        .tap(find.byKey(const ValueKey<String>('node-template-scroll-end')));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    expect(find.text('全部节点'), findsWidgets);
  });

  testWidgets('全部节点 297 个：模板懒建行，不一次全建', (WidgetTester tester) async {
    final AppController app = AppController();
    app.state.manualNodes.addAll(<ProxyNode>[
      for (int i = 1; i <= 297; i++) _node('n$i', '节点$i'),
    ]);
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试场景',
      finalPoolId: 'pool-proxy',
      pools: <ExitPool>[
        ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
      ],
    );
    final EngineController engine = EngineController(app: app);
    addTearDown(() {
      engine.dispose();
      app.dispose();
    });
    tester.view.physicalSize = const Size(390, 1200);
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
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final int built = find.byType(NodePickerRow).evaluate().length;
    expect(built, greaterThan(0));
    expect(built, lessThan(60),
        reason: '297 nodes must lazy-build viewport rows only, built=$built');
    expect(tester.takeException(), isNull);
  });
}
