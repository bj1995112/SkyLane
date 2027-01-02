// 首页四卡统一卡壳：标题进卡 + 展开图标锚点；流量/其他路线默认
// 折叠带摘要，连接/默认出口/网络可折叠且记住；首页样式范围
// 管流量与网络外观、跟随全局、每张 slot 单独覆盖；深色模板
// 标题与底色对比足够。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/network_info.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/widgets/card_system.dart';
import 'package:skylane/ui/widgets/network_card.dart';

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
  test('home scope follows global, slot overrides home, reset refollows', () {
    CardStyleConfig config = CardStyleConfig.factory.withPatch(
      const CardStylePatch(appearance: CardAppearance.cloudWhite),
    );
    expect(
      config
          .resolve(scope: CardStyleScope.home, slotId: 'home.traffic')
          .appearance,
      CardAppearance.cloudWhite,
    );
    config = config.withPatch(
      const CardStylePatch(appearance: CardAppearance.mint),
      scope: CardStyleScope.home,
    );
    expect(
      config
          .resolve(scope: CardStyleScope.home, slotId: 'home.network')
          .appearance,
      CardAppearance.mint,
    );
    config = config.withPatch(
      const CardStylePatch(appearance: CardAppearance.sakura),
      scope: CardStyleScope.home,
      slotId: 'home.traffic',
    );
    expect(
      config
          .resolve(scope: CardStyleScope.home, slotId: 'home.traffic')
          .appearance,
      CardAppearance.sakura,
    );
    expect(
      config
          .resolve(scope: CardStyleScope.home, slotId: 'home.network')
          .appearance,
      CardAppearance.mint,
    );
    config =
        config.resetLayer(scope: CardStyleScope.home, slotId: 'home.traffic');
    expect(
      config
          .resolve(scope: CardStyleScope.home, slotId: 'home.traffic')
          .appearance,
      CardAppearance.mint,
    );
    expect(CardKind.of(scope: CardStyleScope.home), CardKind.home);
    expect(
      CardKind.of(scope: CardStyleScope.home, slotId: 'home.traffic'),
      CardKind.homeTraffic,
    );
    expect(
      CardKind.of(scope: CardStyleScope.home, slotId: 'home.otherRoutes'),
      CardKind.homeOtherRoutes,
    );
    expect(
      CardKind.of(scope: CardStyleScope.home, slotId: 'home.network'),
      CardKind.homeNetwork,
    );
    final CardStyleConfig roundTrip = CardStyleConfig.fromJson(config.toJson());
    expect(roundTrip.scopes.keys, contains(CardStyleScope.home));
  });

  test('fold states persist; every home card defaults folded', () {
    final StoredState fresh = StoredState();
    expect(fresh.homeTrafficCollapsed, isTrue);
    expect(fresh.homeOtherRoutesCollapsed, isTrue);
    expect(fresh.homeConnectionCollapsed, isTrue);
    expect(fresh.homeExitCollapsed, isTrue);
    expect(fresh.homeNetworkCollapsed, isTrue);
    final StoredState folded = StoredState(
      homeConnectionCollapsed: true,
      homeExitCollapsed: true,
      homeNetworkCollapsed: true,
    );
    final StoredState back = StoredState.fromJson(folded.toJson());
    expect(back.homeConnectionCollapsed, isTrue);
    expect(back.homeExitCollapsed, isTrue);
    expect(back.homeNetworkCollapsed, isTrue);
  });

  test('dark appearances keep title/background contrast', () {
    for (final CardAppearance appearance in <CardAppearance>[
      CardAppearance.deepSeaNight,
      CardAppearance.starrySky,
    ]) {
      final ResolvedCardStyle style = CardStyleConfig.factory
          .withPatch(CardStylePatch(appearance: appearance))
          .resolve(scope: CardStyleScope.home, slotId: 'home.network');
      final CardVisualSpec spec = style.visual(SkyPalette.dark);
      final double diff = (spec.titleColor.computeLuminance() -
              spec.backgroundColor.computeLuminance())
          .abs();
      expect(diff, greaterThan(0.35), reason: appearance.name);
    }
  });

  testWidgets('四卡标题进卡带展开图标锚点，折叠后摘要在、状态记住', (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final List<ProxyNode> nodes = <ProxyNode>[_node('1', '香港 01')];
    controller.setHomeCards(<String>[
      HomeCards.connection,
      HomeCards.exit,
      HomeCards.trafficSession,
    ]);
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
    engine.setNodes(nodes);
    tester.view.physicalSize = const Size(720, 6400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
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
    for (final String key in <String>[
      'home-connection-card',
      'home-exit-card',
      'home-traffic-card',
    ]) {
      expect(find.byKey(ValueKey<String>(key)), findsOneWidget, reason: key);
    }
    expect(find.text('连接状态'), findsOneWidget);
    expect(find.text('默认出口'), findsOneWidget);
    expect(find.text('流量与会话'), findsOneWidget);
    // Every card starts folded with its summary.
    expect(controller.homeTrafficCollapsed, isTrue);
    expect(controller.homeConnectionCollapsed, isTrue);
    expect(controller.homeExitCollapsed, isTrue);

    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('home-connection-fold')));
    await tester
        .tap(find.byKey(const ValueKey<String>('home-connection-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.homeConnectionCollapsed, isFalse);
    await tester
        .tap(find.byKey(const ValueKey<String>('home-connection-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.homeConnectionCollapsed, isTrue);
    expect(tester.takeException(), isNull);

    // Default exit is the pool standard card: its fold
    // anchor （展开/收起图标） drives the persisted home-exit fold.
    final Finder exitFold = find.descendant(
      of: find.byKey(const ValueKey<String>('home-exit-card')),
      matching: find.bySemanticsLabel('展开'),
    );
    await tester.ensureVisible(exitFold);
    await tester.tap(exitFold);
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.homeExitCollapsed, isFalse);
    final Finder exitUnfold = find.descendant(
      of: find.byKey(const ValueKey<String>('home-exit-card')),
      matching: find.bySemanticsLabel('收起'),
    );
    await tester.ensureVisible(exitUnfold);
    await tester.tap(exitUnfold);
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.homeExitCollapsed, isTrue);
    expect(find.textContaining('兜底池'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('网络卡统一壳折叠只留标题与摘要', (WidgetTester tester) async {
    bool? expanded;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: NetworkCard(
            connected: false,
            style: CardStyleConfig.factory
                .resolve(scope: CardStyleScope.home, slotId: 'home.network'),
            collapsed: true,
            onExpansionChanged: (bool v) => expanded = v,
            fetcher: (_) => Completer<NetworkSnapshot>().future,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey<String>('home-network-card')),
        findsOneWidget);
    expect(find.text('网络出口'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('home-network-fold')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('network-purity-ring')),
        findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('home-network-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(expanded, isTrue);
    expect(tester.takeException(), isNull);
  });
}
