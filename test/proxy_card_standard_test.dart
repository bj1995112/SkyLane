// 代理页标准卡（流式卡）：三段（订阅 / 出口 /
// 全部节点）标题左+属性紧接标题左对齐+调色板/展开右，
// 摘要 ≤4 事实、状态只说一次，先排右侧开关、文字距
// 开关一字距换行，剩余控件文字后下方右往左续排、
// 更多最右下；展开信息/内容/操作三段整宽在文字流里；
// 存量外观旧 slot 与旧折叠键迁移不丢失且幂等。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';
import 'package:skylane/ui/widgets/card_system.dart';
import 'package:skylane/ui/widgets/node_picker.dart';
import 'package:skylane/ui/widgets/proxy_card_standard.dart';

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

Future<void> _pump(WidgetTester tester) async {
  final AppController app = AppController();
  app.state.subscriptions.add(Subscription(
    id: 'sub1',
    name: '示例订阅',
    url: 'https://example.com/sub?token=fake',
    nodes: <ProxyNode>[_node('n1', '香港 01'), _node('n2', '香港 02')],
    lastUpdatedAt: DateTime(2026, 12, 1, 9, 30),
  ));
  app.state.metaBySubscriptionId['sub1'] = SubscriptionMeta(
    formatLabel: 'Clash YAML',
    containsStrategy: true,
    fetchViaProxy: true,
    expiresAt: DateTime(2027, 2, 1),
  );
  app.state.nodeLatencies['n1'] =
      NodeLatency(latencyMs: 38, checkedAt: DateTime(2026, 12, 1));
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
  );
  final EngineController engine = EngineController(app: app);
  tester.view.physicalSize = const Size(390, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    builder: (BuildContext context, Widget? child) => CardStyleScopeProvider(
      // 存量外观：旧 slot 写法，加载迁移后应落到标准 slot。
      config: CardStyleConfig.fromJson(<String, dynamic>{
        'slots': <String, dynamic>{
          'pool.pool-main': <String, dynamic>{'appearance': 'mint'},
          'subscription.sub1': <String, dynamic>{'appearance': 'sakura'},
        },
      }),
      library: const CardPresetLibrary(),
      onPersist: (_, __) {},
      child: child ?? const SizedBox.shrink(),
    ),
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
}

Finder _section(String prefix, String title) =>
    find.byKey(ValueKey<String>('$prefix-$title'));

void _expectSectionsInOrder(WidgetTester tester, String prefix,
    {bool opsFirst = false}) {
  for (final String title in ProxyCardStandard.sectionTitles) {
    expect(_section(prefix, title), findsOneWidget, reason: '$prefix $title');
    expect(find.text(title), findsWidgets);
  }
  final double infoY = tester.getTopLeft(_section(prefix, '信息')).dy;
  final double contentY = tester.getTopLeft(_section(prefix, '内容')).dy;
  final double actionsY = tester.getTopLeft(_section(prefix, '操作')).dy;
  if (opsFirst) {
    // 全部节点容器展开：信息→操作→内容（操作段是改
    // 测速链接，内容是节点模板列表）。
    expect(infoY, lessThan(actionsY));
    expect(actionsY, lessThan(contentY));
  } else {
    expect(infoY, lessThan(contentY));
    expect(contentY, lessThan(actionsY));
  }
}

int _summaryFieldCount(String prefix) {
  return find
      .byWidgetPredicate((Widget w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('$prefix-'))
      .evaluate()
      .length;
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

  group('存量迁移', () {
    test('旧 slot 外观迁移到标准 slot，幂等，新键优先，节点不动', () {
      final CardStyleConfig legacy = CardStyleConfig.fromJson(
        <String, dynamic>{
          'slots': <String, dynamic>{
            'subscription.sub1': <String, dynamic>{'appearance': 'sakura'},
            'pool.p1': <String, dynamic>{'appearance': 'mint'},
            'single.pol1': <String, dynamic>{'appearance': 'sunset'},
            'node.n1': <String, dynamic>{'appearance': 'minimal'},
            'home.exit': <String, dynamic>{'appearance': 'cloudWhite'},
          },
        },
      );
      expect(
          legacy.slots.keys,
          containsAll(<String>[
            'proxy.subscription.sub1',
            'proxy.pool.p1',
            'proxy.single.pol1',
            'node.n1',
            'home.exit',
          ]));
      expect(legacy.slots.containsKey('pool.p1'), isFalse);
      expect(
          legacy
              .resolve(scope: CardStyleScope.proxy, slotId: 'proxy.pool.p1')
              .appearance,
          CardAppearance.mint);
      // 幂等：再迁移 / 再序列化往返不变。
      expect(legacy.migrateLegacyProxyCardSlots(), same(legacy));
      expect(CardStyleConfig.fromJson(legacy.toJson()), legacy);

      // 新旧并存：标准 slot 胜出，旧键丢弃。
      final CardStyleConfig both = const CardStyleConfig(
        slots: <String, CardStylePatch>{
          'pool.p1': CardStylePatch(appearance: CardAppearance.mint),
          'proxy.pool.p1': CardStylePatch(appearance: CardAppearance.sunset),
        },
      ).migrateLegacyProxyCardSlots();
      expect(both.slots.keys, <String>['proxy.pool.p1']);
      expect(both.slots['proxy.pool.p1']!.appearance, CardAppearance.sunset);
      expect(both.migrateLegacyProxyCardSlots(), same(both));

      // 未迁移的内存配置仍能按标准 slot 解析到旧外观。
      const CardStyleConfig inMemory = CardStyleConfig(
        slots: <String, CardStylePatch>{
          'pool.p1': CardStylePatch(appearance: CardAppearance.mint),
        },
      );
      expect(
          inMemory
              .resolve(scope: CardStyleScope.proxy, slotId: 'proxy.pool.p1')
              .appearance,
          CardAppearance.mint);
      expect(inMemory.hasOverride(slotId: 'proxy.pool.p1'), isTrue);
      expect(CardKind.of(slotId: 'proxy.pool.p1'), CardKind.pool);
      expect(
          CardKind.of(slotId: 'proxy.subscription.s1'), CardKind.subscription);
    });

    test('旧折叠键迁移到标准键，幂等', () {
      final Set<String> migrated = ProxyCardStandard.migrateExpandedKeys(
        legacySourceIds: <String>['sub1'],
        legacyGroupIds: <String>['pool-main', 'single-pol1'],
      );
      expect(migrated, <String>{
        'proxy.subscription:sub1',
        'proxy.pool:pool-main',
        'proxy.single:pol1',
      });
      final Set<String> again = ProxyCardStandard.migrateExpandedKeys(
        legacyGroupIds: migrated,
        standardKeys: migrated,
      );
      expect(again, migrated);
    });

    test('标准 slot / 折叠键命名一致', () {
      expect(
          ProxyCardStandard.slotId(ProxyCardKind.pool, 'p1'), 'proxy.pool.p1');
      expect(
          ProxyCardStandard.slotId(ProxyCardKind.allNodes), 'proxy.allNodes');
      expect(
          ProxyCardStandard.legacySlotId(ProxyCardKind.pool, 'p1'), 'pool.p1');
      expect(ProxyCardStandard.foldKey(ProxyCardKind.single, 'pol1'),
          'proxy.single:pol1');
    });
  });

  testWidgets('订阅卡：标题调色板展开、信息行、右侧开关拖拽图标控件', (WidgetTester tester) async {
    await _pump(tester);
    expect(tester.takeException(), isNull);
    // 标题行：调色板图标（标准 slot）+ 展开图标锚点在最上。
    expect(
        find.byKey(
            const ValueKey<String>('card-style-entry-proxy.subscription.sub1')),
        findsOneWidget);
    final Finder foldBtn =
        find.byKey(const ValueKey<String>('sky-card-expand-capsule'));
    expect(foldBtn, findsOneWidget);
    expect(find.bySemanticsLabel('展开'), findsWidgets);
    expect(find.text('展开'), findsNothing);
    // 调色板图标锚点：语义标签保留，已单独设置时实心。
    expect(find.bySemanticsLabel('调色板'), findsWidgets);
    expect(
        find.byWidgetPredicate((Widget w) =>
            w is Icon &&
            (w.icon == Icons.palette || w.icon == Icons.palette_outlined)),
        findsWidgets);
    expect(find.text('调色板'), findsNothing);
    // 折叠信息行两行（节点/更新；含策略/格式在标题下
    // 属性行，不进摘要）+ 一个主操作（更新）。
    expect(
        find.byKey(const ValueKey<String>('scroll-info-screen')), findsWidgets);
    expect(find.byKey(const ValueKey<String>('sky-card-attribute-row')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('proxy-summary-primary-action')),
        findsOneWidget);
    expect(find.text('含策略'), findsOneWidget);
    expect(find.text('Clash YAML'), findsOneWidget);
    // Folded scroll screen first two queue lines:
    // 节点数 → 更新 (label + two spaces + value).
    expect(find.textContaining('节点数  2 个'), findsOneWidget);
    expect(find.textContaining('更新  '), findsOneWidget);
    // 到期不拼进信息行更新行，折叠时不出现，进展开才说。
    expect(find.textContaining('到期'), findsNothing);
    // 标题行只留调色板+展开：同行、调色板在左。
    final Finder paletteBtn = find.byKey(
        const ValueKey<String>('card-style-entry-proxy.subscription.sub1'));
    expect(tester.getCenter(paletteBtn).dx,
        lessThan(tester.getCenter(foldBtn).dx));
    // Same title row: the 调色板 icon anchor and the
    // 展开 icon anchor overlap vertically (top-aligned row).
    expect(tester.getRect(paletteBtn).overlaps(tester.getRect(foldBtn)),
        isFalse); // side by side, no overlap
    expect(tester.getTopLeft(paletteBtn).dy,
        closeTo(tester.getTopLeft(foldBtn).dy, 6));
    // 下方续排从右往左：更多最右、主操作、主开关、
    // 把手依次往左，同行间距 8。
    final Finder updateBtn =
        find.byKey(const ValueKey<String>('proxy-summary-primary-action'));
    final Finder moreBtn =
        find.byKey(const ValueKey<String>('source-actions-sub1'));
    final Finder enableSwitch =
        find.byKey(const ValueKey<String>('source-enabled-sub1'));
    expect(moreBtn, findsOneWidget);
    expect(enableSwitch, findsOneWidget);
    // 拖拽把手是图标控件（流式卡例外），参与右侧
    // 开关列/续排，不沉续排区。
    expect(find.byIcon(Icons.drag_indicator), findsOneWidget);
    expect(find.text('拖动'), findsNothing);
    expect(find.byKey(const ValueKey<String>('sky-card-action-bar')),
        findsWidgets);
    final Offset dragC = tester.getCenter(find.byIcon(Icons.drag_indicator));
    final Offset switchC = tester.getCenter(enableSwitch);
    final Offset updateC = tester.getCenter(updateBtn);
    final Offset moreC = tester.getCenter(moreBtn);
    // 流式排布精确顺序由模板守；页面层守：拖拽图标
    // 控件与主开关都在右侧开关区（不沉底），主操作/
    // 更多在右侧续排区、各只一份。
    expect(dragC.dx, greaterThan(195),
        reason: 'drag handle in right switch area');
    expect(switchC.dx, greaterThan(195),
        reason: 'main switch in right switch area');
    expect(updateC.dx, greaterThan(195));
    expect(moreC.dx, greaterThan(195));
    // 状态只说一次：开关在右侧开关，摘要/操作段不重复已启用。
    expect(find.text('已启用'), findsNothing);
    // 折叠时三段不出现。
    expect(_section('proxy-section-subscription-sub1', '信息'), findsNothing);

    await tester.tap(foldBtn);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    _expectSectionsInOrder(tester, 'proxy-section-subscription-sub1');
    // 展开同规则：按钮从展开位置向下、文字结束后下方
    // 右往左续排；开关在右侧列不随文字变动、不沉底。
    // 主操作/开关/更多各只出现一次，操作段不重复。
    expect(updateBtn, findsOneWidget);
    expect(tester.getCenter(updateBtn).dx, greaterThan(195));
    expect(find.text('更新'), findsOneWidget);
    expect(find.text('测速'), findsOneWidget);
    expect(enableSwitch, findsOneWidget);
    expect(tester.getCenter(enableSwitch).dx, greaterThan(195),
        reason: 'switch stays in right switch area');
    expect(find.textContaining('流量  无流量配额信息'), findsOneWidget);
    // 展开去重：到期只在信息行到期行说一次，信息段不
    // 再单独重复；含策略/格式只在属性行，不在信息段重复。
    expect(find.textContaining('到期  2027-02-01 到期'), findsOneWidget);
    expect(find.text('2027-02-01 到期'), findsNothing);
    expect(find.text('含策略'), findsOneWidget);
    expect(find.text('Clash YAML'), findsOneWidget);
    expect(moreBtn, findsOneWidget);
    expect(tester.getCenter(moreBtn).dx, greaterThan(195));
  });

  testWidgets('出口池卡：标题调色板展开、信息行、槽位操作，展开三段', (WidgetTester tester) async {
    await _pump(tester);
    await tester.tap(find.text('出口 · 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(
        find.byKey(
            const ValueKey<String>('card-style-entry-proxy.pool.pool-main')),
        findsOneWidget);
    // 信息行三行（当前/成员/测速；类型/模式等属性在
    // 标题下属性行；当前延迟在展开信息，不占摘要）。
    // 折叠默认显示 2 行：当前/成员先露，测速行轮换/
    // 展开才露。
    expect(
        find.byKey(const ValueKey<String>('scroll-info-screen')), findsWidgets);
    expect(find.byKey(const ValueKey<String>('sky-card-attribute-row')),
        findsOneWidget);
    expect(find.text('自动'), findsWidgets);
    // 当前只说一次：字段名已是当前，值不再带本池当前前缀；
    // 成员只说节点数，健康进展开，不打包规则生成与测速时间。
    expect(find.textContaining('当前  香港 01'), findsOneWidget);
    expect(find.textContaining('本池当前'), findsNothing);
    expect(find.textContaining('健康'), findsNothing);
    expect(find.textContaining('生成'), findsNothing);
    expect(find.text('38 ms'), findsNothing);
    // 槽位主操作：测速（内容段面板的测速本池是面板自带
    // 入口，展开后与槽位主操作并存、各出现一次）。
    expect(find.text('测速'), findsOneWidget);
    expect(find.text('测速本池'), findsNothing);

    await tester.ensureVisible(find.text('香港池'));
    await tester.tap(find.text('香港池'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    _expectSectionsInOrder(tester, 'proxy-section-pool-pool-main');
    // 展开信息行全显三行，信息段不重复摘要字段。
    expect(_summaryFieldCount('proxy-section-pool-pool-main-summary'), 0);
    expect(find.textContaining('当前  香港 01'), findsOneWidget);
    expect(find.textContaining('测速'), findsWidgets);
    // 展开后测速/编辑仍走模板槽位参与流式排布，仍只出现一次。
    expect(find.byKey(const ValueKey<String>('proxy-summary-primary-action')),
        findsOneWidget);
    // 信息段：当前延迟在这里说一次。
    expect(find.textContaining('当前延迟'), findsOneWidget);
    // 内容段：共享池面板标准模板，信息+操作 only — no
    // member rows, no search; 编辑 button text only （定版）.
    expect(find.text('编辑'), findsOneWidget);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    expect(find.text('编辑出口池'), findsNothing);
    expect(find.text('测速本池'), findsNothing);
    expect(find.byType(NodePickerRow), findsNothing);
    expect(find.text('搜索池内节点'), findsNothing);
    expect(find.textContaining('选/换节点、增减成员、排除节点都点「编辑」'), findsOneWidget);
    // 操作段：显示在首页保留。
    expect(find.text('显示在首页'), findsOneWidget);
  });

  testWidgets('全部节点区：模板容器三段，节点行同模板，摘要两字段', (WidgetTester tester) async {
    await _pump(tester);
    await tester.tap(find.text('全部 · 2'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('全部节点'), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('card-style-entry-proxy.allNodes')),
        findsOneWidget);
    _expectSectionsInOrder(tester, 'proxy-section-allNodes', opsFirst: true);
    // 节点卡同套模板：标准 NodePickerRow，星标在槽位。
    expect(find.byType(NodePickerRow), findsNWidgets(2));
    expect(find.text('香港 01'), findsWidgets);
    // 展开信息行全显节点/当前两行，信息段不重复；
    // 筛选/排序归 NodeTemplate 筛选条（已选 ×
    // 标签收纳），卡头不再有筛选主操作，测速在模板探针行。
    // 注：全部节点信息段摘要字段由调用方 sliver
    // 拼入（subscriptions_page），与信息行去重需
    // 整合时调用方处理；此处只验信息行在。
    expect(
        find.byKey(const ValueKey<String>('scroll-info-screen')), findsWidgets);
    expect(find.byKey(const ValueKey<String>('node-template-probe')),
        findsOneWidget);
    expect(find.text('测速全部节点'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('all-nodes-probe-url')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('proxy-summary-primary-action')),
        findsNothing);

    // 折叠容器：信息行两行 + 测速主操作，节点行收起。
    final Finder allFold =
        find.byKey(const ValueKey<String>('sky-card-expand-capsule')).first;
    await tester.tap(allFold);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(
        find.byKey(const ValueKey<String>('scroll-info-screen')), findsWidgets);
    expect(find.byType(NodePickerRow), findsNothing);
    expect(find.byKey(const ValueKey<String>('proxy-summary-primary-action')),
        findsOneWidget);
    expect(find.text('测速全部节点'), findsOneWidget);

    // 再展开恢复三段与节点行。
    await tester.tap(
        find.byKey(const ValueKey<String>('sky-card-expand-capsule')).first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(NodePickerRow), findsNWidgets(2));
    _expectSectionsInOrder(tester, 'proxy-section-allNodes', opsFirst: true);
  });
}
