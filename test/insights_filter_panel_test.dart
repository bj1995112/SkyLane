/// 洞察三页签统一筛选面板：页签下方同一折叠摘要行（X/Y +
/// 页签计数保持总数），通用组去向/流量区间/活跃/最近活跃/
/// 协议，专属组目的地类型+来源应用+出口池、按应用来源类型+
/// 出口池、连接规则/出口；占比条与面板同状态双向同步，
/// 多选加规则只含可见行，空结果一键清除。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/insights_page.dart';

KernelConnectionEvent ev(
  String id,
  String domain,
  String outbound,
  int down, {
  int type = 0,
  String? outboundType,
  String? destination,
  String network = 'tcp',
  String rule = '',
  List<String> chain = const <String>[],
  String packageName = '',
  String appName = '',
  String user = '',
}) =>
    KernelConnectionEvent(
      type: type,
      id: id,
      uplinkDelta: 0,
      downlinkDelta: down,
      outbound: outbound,
      outboundType: outboundType ??
          (outbound == 'direct'
              ? 'direct'
              : outbound.isEmpty
                  ? ''
                  : 'selector'),
      rule: rule,
      domain: domain,
      destination: destination ?? (domain.isEmpty ? '' : '$domain:443'),
      network: network,
      chain: chain,
      user: user,
      processInfo: packageName.isEmpty
          ? const KernelProcessInfo()
          : KernelProcessInfo(
              packageNames: <String>[packageName],
              appNames: <String>[appName],
            ),
    );

EngineController makeEngine({DateTime Function()? clock}) {
  final EngineController engine = EngineController(
    store: MemoryEngineStateStore(),
    clock: clock ?? () => DateTime(2026, 12, 31, 20, 45),
  );
  engine.setProfile(RoutingProfile(
    id: 'p-filter',
    name: '筛选测试',
    pools: <ExitPool>[
      ExitPool(id: 'pool1', name: '代理池'),
      ExitPool(id: 'pool2', name: '游戏池'),
    ],
    policies: const <FlowPolicy>[],
  ));
  return engine;
}

Future<void> pumpPage(
  WidgetTester tester,
  EngineController engine, {
  Size size = const Size(900, 3400),
  double textScale = 1,
  String language = SkyLanguage.zhHans,
  ValueChanged<InsightRuleBatchPrefill>? onAddRules,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    SkyL10n(
      language: language,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: InsightsPage(engine: engine, onAddRules: onAddRules),
        ),
      ),
    ),
  );
  await tester.pump();
  // 现在卡默认折叠：展开看完整内容（外部跳转已展开时不误折）。
  if (find
      .byKey(const ValueKey<String>('insights-now-summary'))
      .evaluate()
      .isNotEmpty) {
    await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
    await tester.pump();
  }
}

Future<void> tapText(WidgetTester tester, String text) async {
  final Finder finder = find.text(text);
  await tester.ensureVisible(finder.first);
  await tester.pump();
  await tester.tap(finder.first);
  await tester.pump();
}

Future<void> expandPanel(WidgetTester tester) async {
  await tester
      .tap(find.byKey(const ValueKey<String>('insights-filter-summary')));
  await tester.pump();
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

  testWidgets(
      'unified entry: X/Y summary, tab totals, generic + destination groups, '
      'empty-result clear', (tester) async {
    final EngineController engine = makeEngine();
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'video.example.com', 'HK 01', 20 * 1024 * 1024,
            chain: const <String>['HK 01', '代理池'],
            packageName: 'com.video',
            appName: '视频'),
        ev('b', 'cn.example.com', 'direct', 50 * 1024,
            packageName: 'com.cn', appName: '国内应用'),
        ev('c', 'game.example.com', 'JP 01', 500 * 1024,
            network: 'udp',
            chain: const <String>['JP 01', '游戏池'],
            packageName: 'com.game',
            appName: '游戏'),
        ev('d', '', 'direct', 2048, network: 'udp', destination: '8.8.8.8:53'),
        ev('e', '', 'direct', 1024, destination: '192.168.1.5:80'),
      ],
    ));
    await pumpPage(tester, engine);

    // One collapsed summary under the capsule, X/Y = shown/total.
    expect(find.textContaining('筛选：全部去向 · 显示 5/5'), findsOneWidget);
    expect(find.text('目的地 5'), findsOneWidget);

    await expandPanel(tester);
    for (final String group in <String>[
      '去向',
      '流量区间',
      '活跃',
      '最近活跃',
      '协议',
      '目的地类型',
      '来源应用',
      '出口池',
    ]) {
      expect(find.text(group), findsWidgets, reason: group);
    }

    // 流量区间： only the 20 MB destination is 大流量； the tab
    // count stays the session total.
    await tapText(tester, '大流量 ≥10 MB');
    expect(find.text('video.example.com'), findsWidgets);
    expect(find.text('game.example.com'), findsNothing);
    expect(find.textContaining('显示 1/5'), findsOneWidget);
    expect(find.text('目的地 5'), findsOneWidget);
    await tapText(tester, '大流量 ≥10 MB');
    expect(find.textContaining('显示 5/5'), findsOneWidget);

    // 协议 UDP applies to destinations and, after switching,
    // to apps as well (generic group).
    await tapText(tester, 'UDP');
    expect(find.text('game.example.com'), findsWidgets);
    expect(find.text('8.8.8.8'), findsWidgets);
    expect(find.text('video.example.com'), findsNothing);
    expect(find.textContaining('显示 2/5'), findsOneWidget);
    await tester.tap(find.text('按应用 4'));
    await tester.pump();
    expect(find.text('游戏'), findsWidgets);
    expect(find.text('视频'), findsNothing);
    expect(find.textContaining('显示 2/4'), findsOneWidget);
    expect(find.text('按应用 4'), findsOneWidget);
    await tester.tap(find.text('目的地 5'));
    await tester.pump();
    await tapText(tester, 'UDP');
    expect(find.textContaining('显示 5/5'), findsOneWidget);

    // 目的地类型： public vs LAN IP.
    await tapText(tester, '公网 IP');
    expect(find.text('8.8.8.8'), findsWidgets);
    expect(find.text('192.168.1.5'), findsNothing);
    expect(find.textContaining('显示 1/5'), findsOneWidget);
    await tapText(tester, '公网 IP');
    await tapText(tester, '局域网 IP');
    expect(find.text('192.168.1.5'), findsWidgets);
    expect(find.text('8.8.8.8'), findsNothing);
    await tapText(tester, '局域网 IP');

    // 来源应用 + 出口池 (destination-specific group).
    await tapText(tester, '游戏（com.game）');
    expect(find.text('game.example.com'), findsWidgets);
    expect(find.text('video.example.com'), findsNothing);
    await tapText(tester, '游戏（com.game）');
    await tapText(tester, '游戏池');
    expect(find.text('game.example.com'), findsWidgets);
    expect(find.textContaining('游戏池 · 显示 1/5'), findsOneWidget);

    // Empty result: pool + public-IP cannot both hold; one
    // tap clears everything back to the full list.
    await tapText(tester, '公网 IP');
    expect(find.textContaining('没有匹配当前筛选/搜索的目的地'), findsOneWidget);
    expect(find.textContaining('显示 0/5'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey<String>('insights-empty-clear')));
    await tester.pump();
    expect(find.text('video.example.com'), findsWidgets);
    expect(find.textContaining('筛选：全部去向 · 显示 5/5'), findsOneWidget);
  });

  testWidgets(
      'apps source type/pool, activity/recency, connections rule/exit/ended',
      (tester) async {
    DateTime now = DateTime.now().add(const Duration(hours: 1));
    final EngineController engine = makeEngine(clock: () => now);
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('old', 'old.example.com', 'direct', 3000,
            packageName: 'com.old', appName: '老应用'),
        ev('old', 'old.example.com', 'direct', 0,
            type: 2, packageName: 'com.old', appName: '老应用'),
      ],
    ));
    now = now.add(const Duration(minutes: 40));
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('chat', 'chat.example.com', 'HK 01', 6000,
            rule: '聊天规则',
            chain: const <String>['HK 01', '代理池'],
            packageName: 'com.chat',
            appName: '聊天'),
        ev('in', 'internal.example.com', 'direct', 2000, user: 'skylane-local'),
      ],
    ));
    await pumpPage(tester, engine);
    await tester.tap(find.text('按应用 3'));
    await tester.pump();
    expect(find.textContaining('显示 3/3'), findsOneWidget);
    await expandPanel(tester);
    expect(find.text('来源类型'), findsOneWidget);
    expect(find.text('出口池'), findsOneWidget);
    expect(find.text('目的地类型'), findsNothing);

    // 来源类型： internal bucket only.
    await tester.tap(find.bySemanticsLabel('SkyLane 内部'));
    await tester.pump();
    expect(find.text('聊天'), findsNothing);
    expect(find.textContaining('显示 1/3'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('SkyLane 内部'));
    await tester.pump();

    // 出口池： only the app routed via 代理池.
    await tapText(tester, '代理池');
    expect(find.text('聊天'), findsWidgets);
    expect(find.text('老应用'), findsNothing);
    await tester
        .tap(find.byKey(const ValueKey<String>('insights-filter-clear')));
    await tester.pump();
    expect(find.textContaining('显示 3/3'), findsOneWidget);

    // 活跃 已结束 + 最近活跃 30分钟前 both isolate the old app.
    await tapText(tester, '已结束');
    expect(find.text('老应用'), findsWidgets);
    expect(find.text('聊天'), findsNothing);
    await tapText(tester, '已结束');
    await tapText(tester, '30分钟前');
    expect(find.text('老应用'), findsWidgets);
    expect(find.text('聊天'), findsNothing);
    await tapText(tester, '30分钟前');
    await tapText(tester, '近5分钟');
    expect(find.text('聊天'), findsWidgets);
    expect(find.text('老应用'), findsNothing);
    expect(find.textContaining('显示 2/3'), findsOneWidget);

    // Connections: X/Y counts live+closed, tab count stays
    // the live total; the recency filter still applies.
    await tester.tap(find.text('连接 2'));
    await tester.pump();
    expect(find.textContaining('显示 2/3'), findsOneWidget);
    expect(find.text('连接 2'), findsOneWidget);
    expect(find.text('规则'), findsOneWidget);
    expect(find.text('出口'), findsWidgets);
    await tester
        .tap(find.byKey(const ValueKey<String>('insights-filter-clear')));
    await tester.pump();
    expect(find.textContaining('显示 3/3'), findsOneWidget);
    expect(find.text('已关闭 1'), findsOneWidget);
    expect(find.text('old.example.com'), findsNothing);

    // 规则 / 出口 (connection-specific group).
    await tapText(tester, '聊天规则');
    expect(find.text('chat.example.com'), findsWidgets);
    expect(find.text('internal.example.com'), findsNothing);
    expect(find.textContaining('显示 1/3'), findsOneWidget);
    await tapText(tester, '聊天规则');
    await tapText(tester, 'HK 01');
    expect(find.text('chat.example.com'), findsWidgets);
    expect(find.text('internal.example.com'), findsNothing);
    await tapText(tester, 'HK 01');

    // 活跃 已结束： live rows hide, closed list unfolds.
    await tapText(tester, '已结束');
    expect(find.text('old.example.com'), findsWidgets);
    expect(find.text('chat.example.com'), findsNothing);
    expect(find.textContaining('显示 1/3'), findsOneWidget);
    // 活跃中： closed fold disappears entirely.
    await tapText(tester, '活跃中');
    expect(find.text('chat.example.com'), findsWidgets);
    expect(find.textContaining('已关闭'), findsNothing);
    expect(find.textContaining('显示 2/3'), findsOneWidget);
  });

  testWidgets(
      'share bar and panel share one route state; '
      'multi-select batch only contains visible rows', (tester) async {
    final EngineController engine = makeEngine();
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'a.example.com', '代理池', 4000),
        ev('b', 'b.example.com', 'direct', 3000),
        ev('c', 'c.example.com', '代理池', 2000),
      ],
    ));
    InsightRuleBatchPrefill? batch;
    await pumpPage(tester, engine,
        onAddRules: (InsightRuleBatchPrefill p) => batch = p);
    await expandPanel(tester);

    // Panel → share bar: picking 直连 in the panel lights the
    // share bar's clear action and filters the list.
    await tapText(tester, '直连');
    expect(find.text('b.example.com'), findsWidgets);
    expect(find.text('a.example.com'), findsNothing);
    expect(find.text('取消筛选'), findsOneWidget);
    expect(find.textContaining('筛选：直连 · 显示 1/3'), findsOneWidget);

    // Share bar → panel: tapping the segment again clears,
    // tapping 代理 selects the panel's 走代理 chip.
    await tester
        .tap(find.byKey(const ValueKey<String>('insights-ratio-direct')));
    await tester.pump();
    expect(find.textContaining('筛选：全部去向 · 显示 3/3'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey<String>('insights-ratio-proxy')));
    await tester.pump();
    expect(find.textContaining('筛选：走代理 · 显示 2/3'), findsOneWidget);
    final Semantics proxyChip =
        tester.widget<Semantics>(find.bySemanticsLabel('走代理'));
    expect(proxyChip.properties.selected, isTrue);
    await tapText(tester, '全部去向');
    expect(find.textContaining('显示 3/3'), findsOneWidget);

    // Multi-select: pick a + c, then filter to 直连 — both
    // picks are hidden, so the selection drops to zero and
    // the batch button disables.
    await tester
        .longPress(find.byKey(const ValueKey<String>('dest-a.example.com')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('dest-c.example.com')));
    await tester.pump();
    expect(find.text('已选 2 项'), findsWidgets);
    await tester
        .tap(find.byKey(const ValueKey<String>('insights-ratio-direct')));
    await tester.pump();
    expect(find.text('已选 0 项'), findsWidgets);
    expect(
      tester
          .widget<FilledButton>(
              find.byKey(const ValueKey<String>('insights-batch-add')))
          .onPressed,
      isNull,
    );
    await tester
        .tap(find.byKey(const ValueKey<String>('insights-ratio-direct')));
    await tester.pump();

    // Re-pick a + c under the 代理 filter: the batch contains
    // exactly the visible picks, never the hidden b.
    await tester.tap(find.byKey(const ValueKey<String>('dest-a.example.com')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('dest-c.example.com')));
    await tester.pump();
    expect(find.text('已选 2 项'), findsWidgets);
    await tester
        .tap(find.byKey(const ValueKey<String>('insights-ratio-proxy')));
    await tester.pump();
    expect(find.text('已选 2 项'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey<String>('insights-batch-add')));
    await tester.pump();
    expect(batch, isNotNull);
    expect(batch!.domains,
        containsAll(<String>['a.example.com', 'c.example.com']));
    expect(batch!.domains, hasLength(2));
  });

  testWidgets('english, narrow, large text: summary + panel fit',
      (tester) async {
    final EngineController engine = makeEngine();
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'video.example.com', '代理池', 3000,
            packageName: 'com.video', appName: 'Video'),
        ev('b', 'cn.example.com', 'direct', 1000,
            packageName: 'com.cn', appName: 'CN App'),
      ],
    ));
    await pumpPage(
      tester,
      engine,
      size: const Size(320, 2000),
      textScale: 2.0,
      language: SkyLanguage.english,
    );
    expect(find.textContaining('showing 2/2'), findsOneWidget);
    await expandPanel(tester);
    expect(find.text('Traffic range'), findsOneWidget);
    expect(find.text('Protocol'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
