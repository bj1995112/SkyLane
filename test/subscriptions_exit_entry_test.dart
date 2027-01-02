// 新建出口位置 + 节点选中/移出 + 订阅卡摘要/测速：
// - 新建出口在代理 → 出口筛选行右侧（+ 新建出口），点开
//   新建出口池 / 新建代理链 / 按地区生成三项；通用 + 抽屉
//   只留导入，底部不再有新建区；空出口给新建按钮。
// - 节点选中状态只说一次：勾选表示（勾选框 / 旗帜勾选
//   徽标 / 跳序芯片），不再每张写当前，右下不再有空圈
//   撑高（手动单选内联摘要行、特殊行无空单选圈）。
// - 移出进卡内底部条，紧贴更多左边（NodePickerRow 的
//   removeAction 槽位，本文件只验槽位本身）。
// - 单一卡展开只留信息，换节点走操作段入口开统一模板
//   单选 sheet，不在卡内列节点。
// - 订阅卡展开隐藏重复摘要（节点/更新移信息段），操作段
//   测速并入底部条右往左排；摘要硬封四字段。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';
import 'package:skylane/ui/widgets/node_picker.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
      region: 'HK',
      subscriptionId: 'sub1',
    );

ExitNode _exit(String id, String name) => ExitNode(
      id: id,
      name: name,
      regionCode: 'HK',
      regionName: '中国香港',
      city: '',
      protocol: 'VLESS',
      latencyMs: 60,
      jitterMs: 0,
      lossPercent: 0,
      score: 80,
      loadPercent: 0,
      uptimePercent: 0,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '',
      sourceName: '测试订阅',
      latencyLabel: '60 ms',
    );

Future<EngineController> _pumpPage(
  WidgetTester tester, {
  required bool withData,
  bool withSingle = false,
}) async {
  final AppController app = AppController();
  if (!withData) {
    // 真空出口：无订阅、无池、无规则（默认档案自带预置池，
    // 不算空出口）。
    app.state.activeProfile = RoutingProfile(id: 'empty', name: '空场景');
  }
  if (withData) {
    app.state.subscriptions.add(Subscription(
      id: 'sub1',
      name: '示例订阅',
      url: 'https://example.com/sub?token=<redacted>',
      nodes: <ProxyNode>[_node('n1', '香港 01'), _node('n2', '香港 02')],
      lastUpdatedAt: DateTime(2026, 12, 1, 9, 30),
    ));
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试场景',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-main',
          name: '香港池',
          nodeIds: <String>['n1', 'n2'],
          selectedNodeId: 'n1',
        ),
      ],
      policies: <FlowPolicy>[
        if (withSingle)
          FlowPolicy(
            id: 'pol1',
            name: '单一规则',
            flowClass: FlowClass(id: 'fc1', name: '单一规则'),
            poolId: 'pool-main',
            selectorType: SelectorType.manual,
            selectedNodeId: 'n1',
          ),
      ],
    );
  }
  final EngineController engine = EngineController(app: app);
  addTearDown(() {
    engine.dispose();
    app.dispose();
  });
  tester.view.physicalSize = const Size(390, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: SubscriptionsPage(
        controller: app,
        engine: engine,
        askImportScope: true,
        onAskImportScopeChanged: (_) {},
      ),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 300));
  return engine;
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

  testWidgets('出口筛选行右侧 + 新建出口，点开三项并能进池编辑', (WidgetTester tester) async {
    await _pumpPage(tester, withData: true);
    await tester.tap(find.text('出口 · 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);

    final Finder newExit =
        find.byKey(const ValueKey<String>('new-exit-button'));
    expect(newExit, findsOneWidget);
    expect(find.text('新建出口'), findsOneWidget);
    // 筛选行右侧：新建按钮在筛选芯片右边、同行。
    final Finder chip = find.byKey(const ValueKey<String>('exit-kind-全部'));
    expect(chip, findsOneWidget);
    expect(
        tester.getCenter(newExit).dx, greaterThan(tester.getCenter(chip).dx));
    expect(tester.getCenter(newExit).dy, closeTo(tester.getCenter(chip).dy, 4));

    await tester.tap(newExit);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('new-exit-pool')), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('new-exit-chain')), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('new-exit-region')), findsOneWidget);
    expect(find.text('新建出口池'), findsOneWidget);
    expect(find.text('新建代理链'), findsOneWidget);
    expect(find.text('按地区生成'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('new-exit-pool')));
    await tester.pumpAndSettle();
    // 真打开统一池编辑器，不是空壳。
    expect(
        find.byKey(const ValueKey<String>('pool-editor-name')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('通用 + 抽屉只留导入，底部无新建区', (WidgetTester tester) async {
    await _pumpPage(tester, withData: true);
    await tester.tap(find.byTooltip('添加'));
    await tester.pumpAndSettle();
    expect(find.text('链接订阅'), findsOneWidget);
    expect(find.text('本地文件'), findsOneWidget);
    expect(find.text('粘贴配置'), findsOneWidget);
    expect(find.text('新建出口池'), findsNothing);
    expect(find.text('新建代理链'), findsNothing);
    expect(find.text('按地区生成'), findsNothing);
    expect(find.textContaining('新建出口在「代理 → 出口」'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空出口给新建按钮，点开三项', (WidgetTester tester) async {
    await _pumpPage(tester, withData: false);
    await tester.tap(find.textContaining('出口 ·'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('暂无出口'), findsOneWidget);
    final Finder button = find.text('新建出口');
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('新建出口池'), findsOneWidget);
    expect(find.text('新建代理链'), findsOneWidget);
    expect(find.text('按地区生成'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('订阅卡：展开隐藏摘要、测速在底部右往左、摘要不超四字段', (WidgetTester tester) async {
    await _pumpPage(tester, withData: true);
    int summaryCount() => find
        .byWidgetPredicate((Widget w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>)
                .value
                .startsWith('proxy-summary-subscription-sub1-'))
        .evaluate()
        .length;
    // 折叠摘要两字段（硬封四字段内）。
    expect(summaryCount(), 2);
    expect(summaryCount(), lessThanOrEqualTo(4));
    // 测速已在底部条：更多最右、更新居中、测速在更新左边，
    // 折叠时就在，不必展开到操作段。
    final Finder speed =
        find.byKey(const ValueKey<String>('source-speedtest-sub1'));
    final Finder update =
        find.byKey(const ValueKey<String>('proxy-summary-primary-action'));
    final Finder more =
        find.byKey(const ValueKey<String>('source-actions-sub1'));
    expect(speed, findsOneWidget);
    expect(find.text('测速'), findsOneWidget);
    expect(tester.getCenter(speed).dx, lessThan(tester.getCenter(update).dx));
    expect(tester.getCenter(update).dx, lessThan(tester.getCenter(more).dx));
    expect(tester.getCenter(speed).dy, closeTo(tester.getCenter(more).dy, 0.5));

    await tester
        .tap(find.byKey(const ValueKey<String>('sky-card-expand-capsule')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    // 展开隐藏重复摘要；节点 / 更新只在信息段说一次。
    expect(summaryCount(), 0);
    expect(find.text('2 节点'), findsOneWidget);
    expect(find.textContaining('更新 '), findsOneWidget);
    // 测速仍只一份（底部条），操作段不再放测速按钮。
    expect(speed, findsOneWidget);
    expect(find.text('测速'), findsOneWidget);
    expect(tester.getCenter(speed).dx, lessThan(tester.getCenter(update).dx));
    expect(tester.getCenter(update).dx, lessThan(tester.getCenter(more).dx));
  });

  testWidgets('节点选中只用勾选表示：无当前文字、无右下空圈', (WidgetTester tester) async {
    bool manualPicked = false;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: ListView(
          children: <Widget>[
            // 普通入口选中：旗帜勾选徽标，不写当前。
            NodePickerRow(
              node: _exit('n1', '香港 01'),
              selected: true,
              onTap: () {},
            ),
            // 未选中：无勾选、无空圈。
            NodePickerRow(
              node: _exit('n2', '香港 02'),
              selected: false,
              onTap: () {},
            ),
            // 池编辑成员：typed 成员勾选框表示选中，不再叠勾选
            // 徽标/当前；没有通用控件后门、没有手动单选空圈。
            NodePickerRow(
              node: _exit('n3', '香港 03'),
              selected: true,
              memberChecked: true,
              onMemberCheckedChanged: (bool v) => manualPicked = !v,
              onTap: () {},
            ),
          ],
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('当前'), findsNothing);
    expect(find.byKey(const ValueKey<String>('node-selected-check-n1')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('node-selected-check-n2')),
        findsNothing);
    expect(find.byKey(const ValueKey<String>('node-selected-check-n3')),
        findsNothing);
    expect(find.byType(Checkbox), findsOneWidget);
    // 没有底部操作条被空圈撑起来（三张卡都没有底部条）。
    expect(find.byKey(const ValueKey<String>('sky-card-action-bar')),
        findsNothing);
    expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);
    // 成员勾选框仍真能点，回调拿到新状态。
    await tester
        .tap(find.byKey(const ValueKey<String>('node-member-check-n3')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(manualPicked, isTrue);
  });

  testWidgets('特殊行选中只用勾选：无已指定、无空圈、等高', (WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Column(
          children: <Widget>[
            SpecialNodePickerRow(
              rowKey: const ValueKey<String>('special-direct'),
              label: '直连 DIRECT',
              detail: '手动固定直连，不经代理',
              picked: true,
              onTap: () {},
            ),
            SpecialNodePickerRow(
              rowKey: const ValueKey<String>('special-reject'),
              label: '拦截 REJECT',
              detail: '手动固定拦截，命中流量直接拒绝',
              picked: false,
              onTap: () {},
            ),
          ],
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已指定'), findsNothing);
    expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);
    expect(find.byIcon(Icons.radio_button_checked), findsNothing);
    expect(find.byKey(const ValueKey<String>('special-picked-check')),
        findsOneWidget);
    expect(
      tester
          .getSize(find.byKey(const ValueKey<String>('special-direct')))
          .height,
      closeTo(
          tester
              .getSize(find.byKey(const ValueKey<String>('special-reject')))
              .height,
          0.5),
    );
  });

  testWidgets('移出进卡内底部条，紧贴更多左边', (WidgetTester tester) async {
    bool removed = false;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: NodePickerRow(
          node: _exit('n1', '香港 01'),
          selected: false,
          onTap: () {},
          onNodeMenu: () {},
          removeAction: TextButton(
            key: const ValueKey<String>('node-remove-n1'),
            onPressed: () => removed = true,
            child: const Text('移出'),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    final Finder remove = find.byKey(const ValueKey<String>('node-remove-n1'));
    final Finder more = find.byKey(const ValueKey<String>('node-menu-n1'));
    expect(remove, findsOneWidget);
    expect(more, findsOneWidget);
    // 卡内底部同一排，移出贴更多左边。
    expect(
        tester.getCenter(remove).dy, closeTo(tester.getCenter(more).dy, 0.5));
    expect(tester.getCenter(remove).dx, lessThan(tester.getCenter(more).dx));
    expect(tester.getTopLeft(more).dx - tester.getTopRight(remove).dx,
        closeTo(8, 0.5));
    await tester.tap(remove);
    await tester.pump(const Duration(milliseconds: 300));
    expect(removed, isTrue);
  });

  testWidgets('单一卡：测速文案写清测全部，展开只留信息，换节点走入口',
      (WidgetTester tester) async {
    final EngineController engine =
        await _pumpPage(tester, withData: true, withSingle: true);
    await tester.tap(find.text('出口 · 2'));
    await tester.pump(const Duration(milliseconds: 300));
    final Finder singleChip =
        find.byKey(const ValueKey<String>('exit-kind-单一'));
    await tester.ensureVisible(singleChip);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(singleChip);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    // 名实：测的是全部候选节点，文案写清，不冒充测本节点。
    expect(find.text('测速全部节点'), findsOneWidget);
    int summaryCount(String prefix) => find
        .byWidgetPredicate((Widget w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('$prefix-'))
        .evaluate()
        .length;
    final int folded = summaryCount('proxy-summary-single-pol1');
    expect(folded, greaterThan(0));
    expect(folded, lessThanOrEqualTo(4));
    await tester
        .tap(find.byKey(const ValueKey<String>('sky-card-expand-capsule')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    // 展开隐藏卡头摘要，字段移进信息段，不丢失不重复。
    expect(summaryCount('proxy-summary-single-pol1'), 0);
    expect(summaryCount('proxy-section-single-pol1-summary'), folded);
    expect(find.text('测速全部节点'), findsOneWidget);
    // 展开只留信息：当前节点/走向/入口说明，无节点列表。
    expect(find.textContaining('当前节点 香港 01'), findsOneWidget);
    expect(find.textContaining('走向：本机 → 当前选中节点 → 目标'), findsOneWidget);
    expect(find.text('香港 02'), findsNothing);
    expect(find.text('搜索池内节点'), findsNothing);
    // 换节点走操作段入口：开统一模板单选 sheet 点选切换。
    await tester.ensureVisible(find.text('换节点'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('换节点'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('香港 02'), findsWidgets);
    await tester.ensureVisible(find.text('香港 02').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('香港 02').last);
    await tester.pump(const Duration(milliseconds: 600));
    final FlowPolicy policy =
        engine.profile.policies.firstWhere((p) => p.id == 'pol1');
    expect(policy.directNodeId, 'n2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('节点行：收藏芯片与星标去重、多池当前芯片封顶、地区进展开', (WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: NodePickerRow(
          node: _exit('n1', '香港 01'),
          selected: false,
          favoriteScope: FavoriteScope.global,
          onFavoriteTap: () {},
          otherPoolNames: const <String>['池A', '池B', '池C', '池D'],
          detourName: '上游 01',
          onTap: () {},
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    // 收藏只看星标，无收藏芯片；语义标签带作用域。
    expect(find.text('全局收藏'), findsNothing);
    expect(find.byIcon(Icons.star), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('全局收藏')), findsOneWidget);
    // 多池当前芯片封顶两枚 + 一枚计数。
    expect(find.text('池A 当前'), findsOneWidget);
    expect(find.text('池B 当前'), findsOneWidget);
    expect(find.text('+2 个池当前'), findsOneWidget);
    expect(find.text('池C 当前'), findsNothing);
    // 摘要协议只说协议，地区/来源不拼进协议行；
    // 来源是摘要自己的字段。
    expect(find.text('VLESS'), findsOneWidget);
    expect(find.textContaining('中国香港 · 测试订阅'), findsNothing);
    expect(find.textContaining('来源 测试订阅'), findsOneWidget);
    expect(find.textContaining('中转'), findsNothing);

    await tester.tap(find.text('展开'));
    await tester.pump(const Duration(milliseconds: 300));
    // 展开详情：地区、中转、封顶外的其余池名单。
    expect(find.textContaining('中国香港'), findsOneWidget);
    expect(find.textContaining('经 上游 01 中转'), findsOneWidget);
    expect(find.textContaining('另有 2 个池当前：池C、池D'), findsOneWidget);
  });
}
