// 首页非池卡统一样式按钮（调色板图标锚点，语义标签「调色板」，
// 右上角同一位置）：菜单含折叠样式 / 展开样式 / 主题。默认出口是
// 出口池标准卡（PoolStandardCard），调色板走代理池 slot，
// 没有首页样式菜单/小格/紧凑密度这一套首页版。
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
import 'package:skylane/ui/widgets/card_system.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-0000-0000-00000000000$id',
      region: 'HK',
    );

void main() {
  test('per-card fold/expand styles persist, garbage sanitised', () {
    final StoredState state = StoredState(
      homeCardCollapsedStyles: const <String, String>{
        HomeCards.connection: 'tiles',
        HomeCards.exit: 'line', // default: dropped
        HomeCards.network: 'nope', // unknown style: dropped
        'futureCard': 'tiles', // unknown card: dropped
      },
      homeCardExpandedStyles: const <String, String>{
        HomeCards.trafficSession: 'compact',
        HomeCards.exit: 'compact',
        HomeCards.network: 'standard', // default: dropped
      },
    );
    expect(state.homeCardCollapsedStyles,
        <String, String>{HomeCards.connection: 'tiles'});
    final StoredState back = StoredState.fromJson(state.toJson());
    expect(back.homeCardCollapsedStyles, state.homeCardCollapsedStyles);
    expect(back.homeCardExpandedStyles, <String, String>{
      HomeCards.trafficSession: 'compact',
      HomeCards.exit: 'compact',
    });
    // Old documents without the maps read as defaults.
    final StoredState old = StoredState.fromJson(<String, dynamic>{});
    expect(old.homeCardCollapsedStyles, isEmpty);
    expect(old.homeCardExpandedStyles, isEmpty);
    expect(
        HomeCardCollapsedStyle.fromName('junk'), HomeCardCollapsedStyle.line);
    expect(
        HomeCardExpandedStyle.fromName(null), HomeCardExpandedStyle.standard);
  });

  test('controller snapshot / recommended reset / restore', () {
    final AppController controller = AppController();
    addTearDown(controller.dispose);
    controller
        .setHomeTrafficCollapsedStyle(HomeTrafficCollapsedStyle.dualRings);
    controller.setHomeCardCollapsedStyle(
        HomeCards.exit, HomeCardCollapsedStyle.tiles);
    controller.setHomeCardExpandedStyle(
        HomeCards.connection, HomeCardExpandedStyle.compact);
    final snapshot = controller.homeCardStyleSnapshot();
    controller.resetHomeCardStylesToRecommended();
    expect(controller.homeTrafficCollapsedStyle,
        HomeTrafficCollapsedStyle.fiveTiles);
    expect(controller.homeCardCollapsedStyle(HomeCards.exit),
        HomeCardCollapsedStyle.line);
    expect(controller.homeCardExpandedStyle(HomeCards.connection),
        HomeCardExpandedStyle.standard);
    controller.restoreHomeCardStyles(snapshot);
    expect(controller.homeTrafficCollapsedStyle,
        HomeTrafficCollapsedStyle.dualRings);
    expect(controller.homeCardCollapsedStyle(HomeCards.exit),
        HomeCardCollapsedStyle.tiles);
    expect(controller.homeCardExpandedStyle(HomeCards.connection),
        HomeCardExpandedStyle.compact);
    // Unknown card ids never write.
    controller.setHomeCardExpandedStyle(
        'futureCard', HomeCardExpandedStyle.compact);
    expect(controller.homeCardExpandedStyle('futureCard'),
        HomeCardExpandedStyle.standard);
  });

  test('each home card has its own theme slot and editor kind', () {
    expect(HomeCards.slotId(HomeCards.connection), 'home.connection');
    expect(HomeCards.slotId(HomeCards.trafficSession), 'home.traffic');
    expect(HomeCards.slotId(HomeCards.exit), 'home.exit');
    expect(HomeCards.slotId(HomeCards.otherRoutes), 'home.otherRoutes');
    expect(HomeCards.slotId(HomeCards.network), 'home.network');
    expect(CardKind.of(scope: CardStyleScope.home, slotId: 'home.connection'),
        CardKind.homeConnection);
    expect(CardKind.of(scope: CardStyleScope.home, slotId: 'home.exit'),
        CardKind.homeExit);
    expect(CardKind.of(scope: CardStyleScope.home, slotId: 'home.otherRoutes'),
        CardKind.homeOtherRoutes);
    expect(CardKind.home.previewKinds, <CardKind>[
      CardKind.homeConnection,
      CardKind.homeTraffic,
      CardKind.homeExit,
      CardKind.homeOtherRoutes,
      CardKind.homeNetwork,
    ]);
    // A slot override restyles only that card; siblings keep
    // following the home scope / global.
    final CardStyleConfig config = CardStyleConfig.factory.withPatch(
      const CardStylePatch(appearance: CardAppearance.sakura),
      scope: CardStyleScope.home,
      slotId: 'home.connection',
    );
    expect(
        config
            .resolve(scope: CardStyleScope.home, slotId: 'home.connection')
            .appearance,
        CardAppearance.sakura);
    expect(
        config
            .resolve(scope: CardStyleScope.home, slotId: 'home.exit')
            .appearance,
        isNot(CardAppearance.sakura));
  });

  group('dashboard style buttons', () {
    late AppController controller;
    late EngineController engine;
    CardStyleConfig? persistedConfig;

    Future<void> pumpDashboard(WidgetTester tester,
        {Size physicalSize = const Size(1440, 6400)}) async {
      tester.view.physicalSize = physicalSize;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: CardStyleScopeProvider(
            config: CardStyleConfig.factory,
            library: const CardPresetLibrary(),
            onPersist: (CardStyleConfig config, CardPresetLibrary _) =>
                persistedConfig = config,
            child: Scaffold(
              body: DashboardPage(
                engine: engine,
                controller: controller,
                exits: <ExitNode>[
                  exitNodeOf(_node('1', '香港 01'), sourceName: '测试订阅'),
                ],
                selectedExit:
                    exitNodeOf(_node('1', '香港 01'), sourceName: '测试订阅'),
                onToggleConnection: () async {},
                onExitSelected: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      engine.dispose();
      controller.dispose();
    }

    Future<void> openMenu(WidgetTester tester, String cardId) async {
      final Finder button =
          find.byKey(ValueKey<String>('home-$cardId-style-menu'));
      await tester.ensureVisible(button);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(button);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('折叠样式'), findsOneWidget);
      expect(find.text('展开样式'), findsOneWidget);
      expect(find.text('主题'), findsOneWidget);
    }

    Future<void> pick(WidgetTester tester, String label) async {
      final Finder item = find.ancestor(
        of: find.text(label),
        matching: find.byType(CheckedPopupMenuItem<String>),
      );
      await tester.ensureVisible(item);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(item);
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
    }

    setUp(() {
      persistedConfig = null;
      controller = AppController();
      engine =
          EngineController(app: controller, store: MemoryEngineStateStore());
      engine.applyProfile(
        engine.profile.copyWith(
          finalPoolId: 'pool-proxy',
          finalDirect: false,
          pools: <ExitPool>[
            ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
          ],
          policies: const <FlowPolicy>[],
        ),
      );
      engine.setNodes(<ProxyNode>[_node('1', '香港 01')]);
    });

    testWidgets('非池卡同一位置调色板图标，与出口池卡一致', (WidgetTester tester) async {
      await pumpDashboard(tester);
      // No 样式 text capsule anywhere. 图标锚点口径：
      // 连接/流量/网络三张非池卡与出口池卡一样是调色板
      // 图标锚点（语义标签「调色板」），无「调色板」文字。
      expect(find.text('样式'), findsNothing);
      expect(find.text('调色板'), findsNothing);
      expect(find.byIcon(Icons.palette_outlined), findsWidgets);
      for (final String cardId in <String>[
        HomeCards.connection,
        HomeCards.trafficSession,
        HomeCards.network,
      ]) {
        expect(
            find.descendant(
                of: find.byKey(ValueKey<String>('home-$cardId-style-menu')),
                matching: find.byIcon(Icons.palette_outlined)),
            findsOneWidget,
            reason: cardId);
        expect(
            find.descendant(
                of: find.byKey(ValueKey<String>('home-$cardId-style-menu')),
                matching: find.bySemanticsLabel('调色板')),
            findsOneWidget,
            reason: cardId);
      }
      // Exit pool card: 调色板 icon anchor in the pool
      // template, no home style menu.
      expect(find.byKey(const ValueKey<String>('home-exit-style-menu')),
          findsNothing);
      expect(
          find.descendant(
              of: find.byKey(const ValueKey<String>('home-exit-card')),
              matching: find.bySemanticsLabel('调色板')),
          findsOneWidget);
      expect(
          find.descendant(
              of: find.byKey(const ValueKey<String>('home-exit-card')),
              matching: find.byIcon(Icons.palette_outlined)),
          findsOneWidget);
      const Map<String, String> foldKeys = <String, String>{
        HomeCards.connection: 'home-connection-fold',
        HomeCards.trafficSession: 'home-traffic-collapse-toggle',
        HomeCards.network: 'home-network-fold',
      };
      final List<double> gaps = <double>[];
      for (final MapEntry<String, String> entry in foldKeys.entries) {
        final Finder button =
            find.byKey(ValueKey<String>('home-${entry.key}-style-menu'));
        expect(button, findsOneWidget, reason: entry.key);
        final Rect buttonRect = tester.getRect(button);
        final Rect foldRect =
            tester.getRect(find.byKey(ValueKey<String>(entry.value)));
        // Same spot every card: immediately left of the fold
        // anchor, vertically aligned with it.
        gaps.add(foldRect.left - buttonRect.right);
        expect((buttonRect.center.dy - foldRect.center.dy).abs(), lessThan(12),
            reason: entry.key);
      }
      for (final double gap in gaps) {
        expect(gap, closeTo(gaps.first, 1.5));
      }
      await finish(tester);
    });

    testWidgets('窄屏 360dp 按钮仍在右上角同一位置', (WidgetTester tester) async {
      await pumpDashboard(tester, physicalSize: const Size(720, 6400));
      const Map<String, String> cardKeys = <String, String>{
        HomeCards.connection: 'home-connection-card',
        HomeCards.trafficSession: 'home-traffic-card',
        HomeCards.network: 'home-network-card',
      };
      for (final MapEntry<String, String> entry in cardKeys.entries) {
        final Rect card =
            tester.getRect(find.byKey(ValueKey<String>(entry.value)));
        final Rect button = tester.getRect(
            find.byKey(ValueKey<String>('home-${entry.key}-style-menu')));
        // Top row of the card, right-hand side — never stacked
        // under the title on a phone width.
        expect(button.top - card.top, lessThan(48), reason: entry.key);
        expect(button.center.dx, greaterThan(card.center.dx),
            reason: entry.key);
        expect(card.right - button.right, lessThan(140), reason: entry.key);
      }
      expect(tester.takeException(), isNull);
      await finish(tester);
    });

    testWidgets('折叠样式：连接状态三版、网络信息小格真渲染并记住，出口无小格', (WidgetTester tester) async {
      await pumpDashboard(tester);

      await openMenu(tester, HomeCards.connection);
      expect(find.text('状态主行'), findsOneWidget);
      expect(find.text('节点主行'), findsOneWidget);
      expect(find.text('延迟仪表'), findsOneWidget);
      await pick(tester, '节点主行');
      expect(controller.homeCardCollapsedStyle(HomeCards.connection),
          HomeCardCollapsedStyle.connectionF);
      expect(controller.homeConnectionCollapsed, isTrue);
      expect(find.textContaining('上次节点 · 香港 01'), findsWidgets);
      expect(
          find.byKey(const ValueKey<String>('home-connection-toggle-capsule')),
          findsOneWidget);

      // Exit pool card has no home tiles variant: folded it
      // is the pool summary （当前 / 成员 / 测速）.
      expect(find.byKey(const ValueKey<String>('home-exit-collapsed-tiles')),
          findsNothing);
      expect(controller.homeExitCollapsed, isTrue);

      await openMenu(tester, HomeCards.network);
      await pick(tester, '信息小格');
      expect(controller.homeCardCollapsedStyle(HomeCards.network),
          HomeCardCollapsedStyle.tiles);
      expect(controller.homeNetworkCollapsed, isTrue);
      expect(find.byKey(const ValueKey<String>('home-network-collapsed-tiles')),
          findsOneWidget);
      expect(find.text('所选池'), findsOneWidget);

      // Back to 状态主行 (default E) renders and persists.
      await openMenu(tester, HomeCards.connection);
      await pick(tester, '状态主行');
      expect(controller.homeCardCollapsedStyle(HomeCards.connection),
          HomeCardCollapsedStyle.connectionE);
      await finish(tester);
    });

    testWidgets('展开样式：紧凑密度非池卡高度真变小并记住', (WidgetTester tester) async {
      await pumpDashboard(tester);
      // Expand every card first (all folded by default).
      controller.setHomeTrafficCollapsed(false);
      controller.setHomeConnectionCollapsed(false);
      controller.setHomeExitCollapsed(false);
      controller.setHomeNetworkCollapsed(false);
      await tester.pump(const Duration(milliseconds: 500));
      const Map<String, String> cardKeys = <String, String>{
        HomeCards.connection: 'home-connection-card',
        HomeCards.trafficSession: 'home-traffic-card',
        HomeCards.network: 'home-network-card',
      };
      for (final MapEntry<String, String> entry in cardKeys.entries) {
        final Finder card = find.byKey(ValueKey<String>(entry.value));
        await tester.ensureVisible(card);
        await tester.pump(const Duration(milliseconds: 300));
        final double standardHeight = tester.getSize(card).height;
        await openMenu(tester, entry.key);
        await pick(tester, '紧凑');
        expect(controller.homeCardExpandedStyle(entry.key),
            HomeCardExpandedStyle.compact,
            reason: entry.key);
        await tester.ensureVisible(card);
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.getSize(card).height, lessThan(standardHeight - 4),
            reason: '${entry.key} compact must really shrink');
        // Standard restores the shipped height.
        await openMenu(tester, entry.key);
        await pick(tester, '标准');
        expect(controller.homeCardExpandedStyle(entry.key),
            HomeCardExpandedStyle.standard);
      }
      await finish(tester);
    });

    testWidgets('主题：共用单卡编辑器，只写本卡 slot', (WidgetTester tester) async {
      await pumpDashboard(tester);
      await openMenu(tester, HomeCards.connection);
      await tester.ensureVisible(find.text('主题'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('主题'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('单卡样式'), findsOneWidget);
      expect(find.textContaining('卡片样式 · 连接状态'), findsOneWidget);
      // Pick a different appearance and save.
      final Finder mint = find.text('薄荷');
      await tester.ensureVisible(mint);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(mint);
      await tester.pump(const Duration(milliseconds: 400));
      final Finder save =
          find.byKey(const ValueKey<String>('card-editor-save'));
      await tester.ensureVisible(save);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(save);
      await tester.pump(const Duration(milliseconds: 800));
      expect(tester.takeException(), isNull);
      expect(persistedConfig, isNotNull);
      expect(persistedConfig!.hasOverride(slotId: 'home.connection'), isTrue);
      expect(persistedConfig!.hasOverride(slotId: 'home.exit'), isFalse);
      expect(
          persistedConfig!
              .resolve(scope: CardStyleScope.home, slotId: 'home.connection')
              .appearance,
          CardAppearance.mint);
      await finish(tester);
    });
  });
}
