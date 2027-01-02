// 代理页标准卡（流式卡）：三段（订阅 / 出口 / 全部节点）
// 标题行只留标题+调色板+展开，属性行紧跟标题，摘要 ≤4
// 真实字段常显（折叠展开都在卡头，状态只说一次），开关
// 流式排布（头部收藏/拖拽紧贴主开关、余下适应文字、
// 更多汉字恒最右下，无底部操作条/沉底），展开信息/内容/
// 操作三段整宽在文字与开关之后；存量外观旧 slot 与旧
// 折叠键迁移不丢失且幂等。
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

void _expectSectionsInOrder(WidgetTester tester, String prefix) {
  for (final String title in ProxyCardStandard.sectionTitles) {
    expect(_section(prefix, title), findsOneWidget, reason: '$prefix $title');
    expect(find.text(title), findsWidgets);
  }
  final double infoY = tester.getTopLeft(_section(prefix, '信息')).dy;
  final double contentY = tester.getTopLeft(_section(prefix, '内容')).dy;
  final double actionsY = tester.getTopLeft(_section(prefix, '操作')).dy;
  expect(infoY, lessThan(contentY));
  expect(contentY, lessThan(actionsY));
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

  testWidgets('订阅卡：标题行调色板+展开、摘要常显、头部拖拽紧贴主开关、流式更多最右下',
      (WidgetTester tester) async {
    await _pump(tester);
    expect(tester.takeException(), isNull);
    // 标题行：调色板（标准 slot）+ 展开胶囊在最上。
    expect(
        find.byKey(
            const ValueKey<String>('card-style-entry-proxy.subscription.sub1')),
        findsOneWidget);
    final Finder foldBtn =
        find.byKey(const ValueKey<String>('sky-card-expand-capsule'));
    expect(foldBtn, findsOneWidget);
    expect(find.text('展开'), findsWidgets);
    // 折叠摘要两字段（节点/更新；含策略/格式在标题下
    // 属性行，不进摘要）+ 一个主操作（更新）。
    expect(_summaryFieldCount('proxy-summary-subscription-sub1'), 2);
    expect(find.byKey(const ValueKey<String>('sky-card-attribute-row')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('proxy-summary-primary-action')),
        findsOneWidget);
    expect(find.text('含策略'), findsOneWidget);
    expect(find.text('Clash YAML'), findsOneWidget);
    expect(find.text('2 节点'), findsOneWidget);
    // 到期不拼进摘要更新字段，折叠时不出现，进展开才说。
    expect(find.textContaining('到期'), findsNothing);
    expect(
        find.descendant(
          of: find.byKey(
              const ValueKey<String>('proxy-summary-subscription-sub1-更新')),
          matching: find.textContaining('到期'),
        ),
        findsNothing);
    // 标题行只留调色板+展开：同行、调色板在左。
    final Finder paletteBtn = find.byKey(
        const ValueKey<String>('card-style-entry-proxy.subscription.sub1'));
    expect(tester.getCenter(paletteBtn).dx,
        lessThan(tester.getCenter(foldBtn).dx));
    expect(tester.getCenter(paletteBtn).dy,
        closeTo(tester.getCenter(foldBtn).dy, 2));
    // 头部行：把手紧贴启用主开关前面、同行、展开正
    // 下方；更新与更多流式跟后，更多最右下，无底部条。
    final Finder updateBtn =
        find.byKey(const ValueKey<String>('proxy-summary-primary-action'));
    final Finder moreBtn =
        find.byKey(const ValueKey<String>('source-actions-sub1'));
    final Finder enableSwitch =
        find.byKey(const ValueKey<String>('source-enabled-sub1'));
    expect(moreBtn, findsOneWidget);
    expect(enableSwitch, findsOneWidget);
    expect(find.byIcon(Icons.drag_handle), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('sky-card-switch-layer')),
        findsNothing);
    expect(find.byKey(const ValueKey<String>('sky-card-action-bar')),
        findsNothing);
    final Offset dragC = tester.getCenter(find.byIcon(Icons.drag_handle));
    final Offset switchC = tester.getCenter(enableSwitch);
    final Offset updateC = tester.getCenter(updateBtn);
    final Offset moreC = tester.getCenter(moreBtn);
    expect(switchC.dy, closeTo(dragC.dy, 0.5),
        reason: 'drag and main switch share the head row');
    expect(switchC.dx, greaterThan(dragC.dx),
        reason: 'drag before the main switch');
    // 默认序测速在更新前：测速先占右列，更新与更多
    // 流式跟后，更多恒最右下（可与更新同整行）。
    expect(updateC.dy, greaterThan(switchC.dy), reason: 'update below head');
    expect(moreC.dy, greaterThanOrEqualTo(updateC.dy),
        reason: 'more after update, most right-bottom');
    expect(moreC.dx, greaterThan(updateC.dx), reason: 'more rightmost');
    expect(tester.getTopRight(updateBtn).dx,
        lessThan(tester.getTopRight(moreBtn).dx),
        reason: 'update left of more in the flow row');
    expect(tester.getTopRight(moreBtn).dx,
        closeTo(tester.getTopRight(enableSwitch).dx, 0.5),
        reason: 'more and main switch share the right edge');
    expect(
        tester.getTopLeft(enableSwitch).dx -
            tester.getTopRight(find.byIcon(Icons.drag_handle)).dx,
        greaterThan(0),
        reason: 'drag tight before the main switch');
    expect(dragC.dy,
        greaterThanOrEqualTo(tester.getBottomLeft(find.text('含策略')).dy - 28),
        reason: 'head row beside attribute/summary, under expand');
    final double updateX = tester.getCenter(updateBtn).dx;
    final double updateY = tester.getCenter(updateBtn).dy;
    final double moreX = tester.getCenter(moreBtn).dx;
    // 状态只说一次：开关在头部行，摘要/操作段不重复已启用。
    expect(find.text('已启用'), findsNothing);
    // 折叠时三段不出现。
    expect(_section('proxy-section-subscription-sub1', '信息'), findsNothing);

    await tester.tap(foldBtn);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    _expectSectionsInOrder(tester, 'proxy-section-subscription-sub1');
    // 展开后摘要常显、开关不移位不沉底（仍在三段
    // 上面）：主操作/开关/更多各只出现一次、位置不变；
    // 操作段只剩测速，不重复更新/启用。
    expect(updateBtn, findsOneWidget);
    expect(tester.getCenter(updateBtn).dx, closeTo(updateX, 0.5));
    expect(tester.getCenter(updateBtn).dy, closeTo(updateY, 0.5),
        reason: '展开不沉底：更新位置不变');
    expect(find.text('更新'), findsOneWidget);
    expect(find.text('测速'), findsOneWidget);
    expect(enableSwitch, findsOneWidget);
    expect(
        tester.getCenter(enableSwitch).dy,
        lessThan(tester
            .getTopLeft(_section('proxy-section-subscription-sub1', '信息'))
            .dy),
        reason: 'head row above the expanded sections');
    expect(tester.getCenter(enableSwitch).dy,
        lessThan(tester.getCenter(updateBtn).dy),
        reason: 'head row above the flow row');
    expect(find.textContaining('无流量配额信息'), findsOneWidget);
    // 展开：摘要常显不移进信息段；到期在信息段单独
    // 说一次；含策略/格式只在属性行，不重复。
    expect(_summaryFieldCount('proxy-summary-subscription-sub1'), 2);
    expect(_summaryFieldCount('proxy-section-subscription-sub1-summary'), 0);
    expect(find.text('2027-02-01 到期'), findsOneWidget);
    expect(find.text('含策略'), findsOneWidget);
    expect(find.text('Clash YAML'), findsOneWidget);
    expect(moreBtn, findsOneWidget);
    expect(tester.getCenter(moreBtn).dx, closeTo(moreX, 0.5));
    // 更多不沉到操作段下方：仍在三段上方最右。
    expect(
        tester.getCenter(moreBtn).dy,
        lessThan(tester
            .getTopLeft(_section('proxy-section-subscription-sub1', '信息'))
            .dy));
  });

  testWidgets('出口池卡：标题行调色板+展开、摘要常显、流式开关，展开三段且成员面板原样',
      (WidgetTester tester) async {
    await _pump(tester);
    await tester.tap(find.text('出口 · 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(
        find.byKey(
            const ValueKey<String>('card-style-entry-proxy.pool.pool-main')),
        findsOneWidget);
    // 摘要三字段（当前/成员/测速；类型/模式等属性在
    // 标题下属性行，摘要去重不重复模式；当前延迟在
    // 展开信息，不占摘要）。
    expect(_summaryFieldCount('proxy-summary-pool-pool-main'), 3);
    expect(find.byKey(const ValueKey<String>('sky-card-attribute-row')),
        findsOneWidget);
    expect(find.text('自动'), findsWidgets);
    // 当前只说一次：字段名已是当前，值不再带本池当前前缀；
    // 成员只说节点数，健康进展开，不打包规则生成与测速时间。
    expect(find.textContaining('当前 香港 01'), findsOneWidget);
    expect(find.textContaining('本池当前'), findsNothing);
    final Finder memberField =
        find.byKey(const ValueKey<String>('proxy-summary-pool-pool-main-成员'));
    expect(memberField, findsOneWidget);
    expect(
        find.descendant(of: memberField, matching: find.textContaining('健康')),
        findsNothing); // 健康明细进展开，摘要一字段一事实
    expect(
        find.descendant(of: memberField, matching: find.textContaining('测速')),
        findsNothing);
    expect(
        find.descendant(of: memberField, matching: find.textContaining('生成')),
        findsNothing);
    expect(
        find.byKey(const ValueKey<String>('proxy-summary-pool-pool-main-测速')),
        findsOneWidget);
    expect(find.text('38 ms'), findsNothing);
    // 流式主操作：测速（内容段面板的测速本池是面板自带
    // 入口，展开后与流式测速并存、各出现一次）。
    expect(find.text('测速'), findsOneWidget);
    expect(find.text('测速本池'), findsNothing);

    await tester.ensureVisible(find.text('香港池'));
    await tester.tap(find.text('香港池'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    _expectSectionsInOrder(tester, 'proxy-section-pool-pool-main');
    // 展开摘要常显：当前/成员/测速仍在卡头说一次，
    // 不移进信息段重复。
    expect(_summaryFieldCount('proxy-summary-pool-pool-main'), 3);
    expect(_summaryFieldCount('proxy-section-pool-pool-main-summary'), 0);
    expect(find.textContaining('当前 香港 01'), findsOneWidget);
    // 展开后测速流式开关仍在三段上方、不沉底。
    expect(find.byKey(const ValueKey<String>('proxy-summary-primary-action')),
        findsOneWidget);
    expect(
        tester
            .getCenter(find
                .byKey(const ValueKey<String>('proxy-summary-primary-action')))
            .dy,
        lessThan(tester
            .getTopLeft(_section('proxy-section-pool-pool-main', '信息'))
            .dy));
    expect(find.byKey(const ValueKey<String>('sky-card-action-bar')),
        findsNothing);
    // 信息段：当前延迟在这里说一次。
    expect(find.textContaining('当前延迟'), findsOneWidget);
    // 内容段：共享池面板标准模板（编辑/测速/成员行）。
    expect(find.text('编辑出口池'), findsOneWidget);
    expect(find.text('测速本池'), findsNothing);
    expect(find.byType(NodePickerRow), findsWidgets);
    // 操作段：显示在首页保留。
    expect(find.text('显示在首页'), findsOneWidget);
  });

  testWidgets('全部节点区：模板容器三段，节点行同模板，摘要四字段', (WidgetTester tester) async {
    await _pump(tester);
    await tester.tap(find.text('全部 · 2'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('全部节点'), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('card-style-entry-proxy.allNodes')),
        findsOneWidget);
    _expectSectionsInOrder(tester, 'proxy-section-allNodes');
    // 节点卡同套模板：标准 NodePickerRow，星标在头部行。
    expect(find.byType(NodePickerRow), findsNWidgets(2));
    expect(find.text('香港 01'), findsWidgets);
    // 展开摘要常显：节点/筛选/排序/当前四字段仍在
    // 卡头说一次，筛选流式开关在三段上方。
    expect(_summaryFieldCount('proxy-summary-allNodes'), 4);
    expect(_summaryFieldCount('proxy-section-allNodes-summary'), 0);
    expect(find.byKey(const ValueKey<String>('proxy-summary-primary-action')),
        findsOneWidget);
    expect(find.text('筛选'), findsOneWidget);
    expect(find.textContaining('延迟评分'), findsOneWidget);

    // 折叠容器：只剩四字段摘要 + 筛选主操作，节点行收起。
    final Finder allFold =
        find.byKey(const ValueKey<String>('sky-card-expand-capsule')).first;
    await tester.tap(allFold);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(_summaryFieldCount('proxy-summary-allNodes'), 4);
    expect(find.byType(NodePickerRow), findsNothing);
    expect(find.byKey(const ValueKey<String>('proxy-summary-primary-action')),
        findsOneWidget);
    expect(find.text('筛选'), findsOneWidget);

    // 再展开恢复三段与节点行。
    await tester.tap(
        find.byKey(const ValueKey<String>('sky-card-expand-capsule')).first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(NodePickerRow), findsNWidgets(2));
    _expectSectionsInOrder(tester, 'proxy-section-allNodes');
  });
}
