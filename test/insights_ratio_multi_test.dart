/// 洞察占比条点段筛选 + 多选批量加入规则 + 已加规则标记：
/// session route share bar (real buckets only), one shared
/// route filter across 目的地/按应用/连接， long-press
/// multi-select with batch prefill, deterministic 已加 marking,
/// and the openRequest landing contract （流量卡： 应用 →
/// 按应用；代理/直连/未知 → 连接 + 对应筛选）.
library;

import 'dart:io';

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
  String? outboundType,
  String? destination,
  String packageName = '',
  String appName = '',
  String inbound = '',
  String inboundType = '',
  String user = '',
  String source = '',
}) =>
    KernelConnectionEvent(
      type: 0,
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
      rule: '',
      domain: domain,
      destination: destination ?? (domain.isEmpty ? '' : '$domain:443'),
      network: 'tcp',
      inbound: inbound,
      inboundType: inboundType,
      user: user,
      source: source,
      processInfo: packageName.isEmpty
          ? const KernelProcessInfo()
          : KernelProcessInfo(
              packageNames: <String>[packageName],
              appNames: <String>[appName],
            ),
    );

FlowPolicy policy(String id, FlowClass flowClass, {bool enabled = true}) =>
    FlowPolicy(
      id: id,
      name: id,
      flowClass: flowClass,
      enabled: enabled,
    );

EngineController makeEngine(
    {List<FlowPolicy> policies = const <FlowPolicy>[]}) {
  final EngineController engine = EngineController(
    store: MemoryEngineStateStore(),
    // Fixed clock: row times (and the golden) never drift.
    clock: () => DateTime(2026, 12, 31, 20, 45),
  );
  engine.setProfile(RoutingProfile(
    id: 'p-ratio',
    name: '占比测试',
    pools: <ExitPool>[ExitPool(id: 'pool1', name: '代理池')],
    policies: policies,
  ));
  return engine;
}

Future<void> pumpPage(
  WidgetTester tester,
  EngineController engine, {
  Size size = const Size(900, 2600),
  double textScale = 1,
  String language = SkyLanguage.zhHans,
  ValueChanged<InsightRuleBatchPrefill>? onAddRules,
  InsightsOpenRequest? openRequest,
  int openRequestId = 0,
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
          body: InsightsPage(
            engine: engine,
            onAddRules: onAddRules,
            openRequest: openRequest,
            openRequestId: openRequestId,
          ),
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

Future<void> loadFonts() async {
  final File cjkFile =
      File('/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
  if (!cjkFile.existsSync()) return;
  final Uint8List cjk = await cjkFile.readAsBytes();
  final File boldFile =
      File('/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc');
  final Uint8List? cjkBold =
      boldFile.existsSync() ? await boldFile.readAsBytes() : null;
  for (final String family in <String>[
    'Space Grotesk',
    'Inter',
    'JetBrains Mono',
    'Roboto',
    'PingFang SC',
    'sans-serif',
  ]) {
    final FontLoader loader = FontLoader(family)
      ..addFont(Future<ByteData>.value(ByteData.sublistView(cjk)));
    if (cjkBold != null) {
      loader.addFont(Future<ByteData>.value(ByteData.sublistView(cjkBold)));
    }
    await loader.load();
  }
  final File icons = File(
    '../../tools/flutter/bin/cache/artifacts/material_fonts/'
    'MaterialIcons-Regular.otf',
  );
  if (icons.existsSync()) {
    final Uint8List bytes = await icons.readAsBytes();
    final FontLoader loader = FontLoader('MaterialIcons')
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  }
}

/// SnackBars animate in/out on timers; step the fake clock so
/// entrance/exit animations actually run between frames.
Future<void> pumpSteps(WidgetTester tester, int steps) async {
  for (int i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(() async {
    await loadFonts();
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  testWidgets('share bar: real buckets only, tap segment filters all tabs',
      (tester) async {
    final EngineController engine = makeEngine();
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'video.example.com', '代理池', 3000,
            packageName: 'com.video', appName: '视频'),
        ev('b', 'cn.example.com', 'direct', 1000,
            packageName: 'com.cn', appName: '国内应用'),
        ev('c', 'mystery.example.com', '', 0),
      ],
    ));
    await pumpPage(tester, engine);

    // 口径 + percent + traffic; 拦截/DNS have no real hits, so
    // they do not show at all.
    expect(find.text('会话去向占比'), findsOneWidget);
    expect(find.textContaining('本次会话 · 按已记录命中统计'), findsOneWidget);
    expect(find.text('代理 75% · 2.9 KB'), findsOneWidget);
    expect(find.text('直连 25% · 1000 B'), findsOneWidget);
    expect(find.text('未知去向 0% · 0 B'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('insights-ratio-block')),
        findsNothing);
    expect(
        find.byKey(const ValueKey<String>('insights-ratio-dns')), findsNothing);

    // Tap the 直连 segment: destinations filter.
    await tester
        .tap(find.byKey(const ValueKey<String>('insights-ratio-direct')));
    await tester.pump();
    expect(find.text('cn.example.com'), findsWidgets);
    expect(find.text('video.example.com'), findsNothing);
    expect(find.text('mystery.example.com'), findsNothing);
    expect(find.textContaining('已按「直连」筛选'), findsOneWidget);

    // Same filter on 按应用 and 连接.
    await tester.tap(find.text('按应用 3'));
    await tester.pump();
    expect(find.text('国内应用'), findsWidgets);
    expect(find.text('视频'), findsNothing);
    await tester.tap(find.text('连接 3'));
    await tester.pump();
    expect(find.textContaining('筛选：直连'), findsOneWidget);
    expect(find.text('cn.example.com'), findsWidgets);
    expect(find.text('video.example.com'), findsNothing);

    // Tap the segment again: filter clears everywhere.
    await tester
        .tap(find.byKey(const ValueKey<String>('insights-ratio-direct')));
    await tester.pump();
    expect(find.text('video.example.com'), findsWidgets);
    expect(find.textContaining('筛选：全部去向'), findsOneWidget);
  });

  testWidgets('block/DNS buckets appear only with real data; chips switch',
      (tester) async {
    final EngineController engine = makeEngine();
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'ads.example.com', 'block', 100, outboundType: 'block'),
        ev('b', 'dns.example.com', 'dns', 100, outboundType: 'dns'),
        ev('c', 'mystery.example.com', '', 100),
      ],
    ));
    await pumpPage(tester, engine);
    expect(find.byKey(const ValueKey<String>('insights-ratio-block')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('insights-ratio-dns')),
        findsOneWidget);

    // Connections tab: filter chips include DNS + 未知去向 and
    // can switch the shared filter by hand.
    await tester.tap(find.text('连接 3'));
    await tester.pump();
    await tester.tap(find.textContaining('筛选：'));
    await tester.pump();
    await tester.tap(find.text('DNS'));
    await tester.pump();
    expect(find.text('dns.example.com'), findsWidgets);
    expect(find.text('ads.example.com'), findsNothing);
    await tester.tap(find.text('未知去向'));
    await tester.pump();
    expect(find.text('mystery.example.com'), findsWidgets);
    expect(find.text('dns.example.com'), findsNothing);
    expect(find.textContaining('筛选：未知'), findsOneWidget);
  });

  testWidgets(
      'openRequest landing: apps tab for 应用， connections + '
      'decision filter for 代理/直连/未知', (tester) async {
    final EngineController engine = makeEngine();
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'video.example.com', '代理池', 3000,
            packageName: 'com.video', appName: '视频'),
        ev('b', 'cn.example.com', 'direct', 1000,
            packageName: 'com.cn', appName: '国内应用'),
        ev('c', 'mystery.example.com', '', 500),
      ],
    ));

    // 流量卡点应用 → 按应用详细 (init).
    await pumpPage(tester, engine,
        openRequest: (target: InsightsOpenTarget.apps, decision: null),
        openRequestId: 1);
    expect(find.text('视频'), findsWidgets);
    expect(find.text('国内应用'), findsWidgets);
    expect(find.textContaining('已关闭'), findsNothing);

    // 点代理出去 → 连接详细 + 代理筛选 (didUpdate, id bump).
    await pumpPage(tester, engine,
        openRequest: (
          target: InsightsOpenTarget.connections,
          decision: DecisionKind.proxy
        ),
        openRequestId: 2);
    expect(find.textContaining('已关闭'), findsOneWidget);
    expect(find.textContaining('筛选：走代理'), findsOneWidget);
    expect(find.text('video.example.com'), findsWidgets);
    expect(find.text('cn.example.com'), findsNothing);

    // 点直连 → 连接 + 直连筛选.
    await pumpPage(tester, engine,
        openRequest: (
          target: InsightsOpenTarget.connections,
          decision: DecisionKind.direct
        ),
        openRequestId: 3);
    expect(find.textContaining('筛选：直连'), findsOneWidget);
    expect(find.text('cn.example.com'), findsWidgets);
    expect(find.text('video.example.com'), findsNothing);

    // 点未知 → 连接 + 未知筛选.
    await pumpPage(tester, engine,
        openRequest: (
          target: InsightsOpenTarget.connections,
          decision: DecisionKind.unknown
        ),
        openRequestId: 4);
    expect(find.textContaining('筛选：未知'), findsOneWidget);
    expect(find.text('mystery.example.com'), findsWidgets);
    expect(find.text('cn.example.com'), findsNothing);

    // A steady request must not re-apply over the user's own
    // tab switch when the parent rebuilds with the same id.
    await tester.tap(find.text('目的地 3'));
    await tester.pump();
    expect(find.text('mystery.example.com'), findsWidgets);
    await pumpPage(tester, engine,
        openRequest: (
          target: InsightsOpenTarget.connections,
          decision: DecisionKind.unknown
        ),
        openRequestId: 4);
    expect(find.textContaining('已关闭'), findsNothing);
    expect(find.text('mystery.example.com'), findsWidgets);
  });

  testWidgets('destination multi-select: batch skips added + LAN explained',
      (tester) async {
    final EngineController engine = makeEngine(policies: <FlowPolicy>[
      policy(
        'p-added',
        FlowClass(
          id: 'c-added',
          name: '已加',
          domains: <String>['added.example.com'],
        ),
      ),
    ]);
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'a.example.com', '代理池', 4000),
        ev('b', 'b.example.com', '代理池', 3000),
        ev('c', '', 'direct', 2000, destination: '8.8.8.8:53'),
        ev('d', '', 'direct', 1500, destination: '192.168.1.5:80'),
        ev('e', 'added.example.com', '代理池', 1000),
      ],
    ));
    InsightRuleBatchPrefill? batch;
    await pumpPage(tester, engine,
        onAddRules: (InsightRuleBatchPrefill p) => batch = p);

    // 已加标记 on the covered row only.
    expect(find.text('已加规则'), findsOneWidget);

    // Long-press enters multi-select with that row ticked.
    await tester
        .longPress(find.byKey(const ValueKey<String>('dest-a.example.com')));
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('insights-multi-bar')),
        findsOneWidget);
    expect(find.text('已选 1 项'), findsWidgets);
    expect(
      tester
          .widget<Checkbox>(
              find.byKey(const ValueKey<String>('dest-check-a.example.com')))
          .value,
      isTrue,
    );
    // LAN row: disabled checkbox + reason in the row.
    expect(find.textContaining('局域网/内部地址，不可加入规则'), findsOneWidget);
    expect(
      tester
          .widget<Checkbox>(
              find.byKey(const ValueKey<String>('dest-check-192.168.1.5')))
          .onChanged,
      isNull,
    );

    // Tick b, the public IP and (by hand) the already-added row.
    await tester.tap(find.byKey(const ValueKey<String>('dest-b.example.com')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('dest-8.8.8.8')));
    await tester.pump();
    await tester
        .tap(find.byKey(const ValueKey<String>('dest-added.example.com')));
    await tester.pump();
    expect(find.text('已选 4 项'), findsWidgets);

    // Tapping the LAN row explains instead of selecting.
    await tester.tap(find.byKey(const ValueKey<String>('dest-192.168.1.5')));
    await tester.pump();
    expect(find.text('已选 4 项'), findsWidgets);
    expect(find.textContaining('不可加入规则'), findsWidgets);
    await pumpSteps(tester, 30);

    // Batch: IP rides in domains, added row skipped with notice.
    await tester.tap(find.byKey(const ValueKey<String>('insights-batch-add')));
    await pumpSteps(tester, 5);
    expect(batch, isNotNull);
    expect(batch!.domains, hasLength(3));
    expect(batch!.domains,
        containsAll(<String>['a.example.com', 'b.example.com', '8.8.8.8']));
    expect(batch!.packageNames, isEmpty);
    expect(find.textContaining('已跳过 1 项'), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('insights-multi-bar')), findsNothing);
    await pumpSteps(tester, 30);
  });

  testWidgets('select-all visible excludes added/unselectable, toggles off',
      (tester) async {
    final EngineController engine = makeEngine(policies: <FlowPolicy>[
      policy(
        'p-added',
        FlowClass(
          id: 'c-added',
          name: '已加',
          domains: <String>['added.example.com'],
        ),
      ),
    ]);
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'a.example.com', '代理池', 4000),
        ev('b', 'b.example.com', '代理池', 3000),
        ev('d', '', 'direct', 1500, destination: '192.168.1.5:80'),
        ev('e', 'added.example.com', '代理池', 1000),
      ],
    ));
    await pumpPage(tester, engine, onAddRules: (_) {});

    await tester
        .longPress(find.byKey(const ValueKey<String>('dest-a.example.com')));
    await tester.pump();
    await tester.tap(find.text('全选当前可见'));
    await tester.pump();
    // a + b only: added and LAN are excluded from select-all.
    expect(find.text('已选 2 项'), findsWidgets);
    await tester.tap(find.text('取消全选当前可见'));
    await tester.pump();
    expect(find.text('已选 0 项'), findsWidgets);
    expect(
      tester
          .widget<FilledButton>(
              find.byKey(const ValueKey<String>('insights-batch-add')))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(
        find.byKey(const ValueKey<String>('insights-multi-bar')), findsNothing);
  });

  testWidgets('app multi-select: internal/LAN/unidentified unselectable',
      (tester) async {
    final EngineController engine = makeEngine(policies: <FlowPolicy>[
      policy(
        'p-video',
        FlowClass(
          id: 'c-video',
          name: '视频已加',
          packageNames: <String>['com.video'],
        ),
      ),
    ]);
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'chat.example.com', '代理池', 5000,
            packageName: 'com.chat', appName: '聊天'),
        ev('b', 'video.example.com', '代理池', 4000,
            packageName: 'com.video', appName: '视频'),
        ev('c', 'internal.example.com', 'direct', 3000, user: 'skylane-local'),
        ev('d', 'lan.example.com', '代理池', 2000,
            inbound: 'lan-in', source: '192.168.1.8:1234'),
        ev('e', 'unknown.example.com', '代理池', 1000,
            inbound: 'tun-in', inboundType: 'tun'),
      ],
    ));
    InsightRuleBatchPrefill? batch;
    await pumpPage(tester, engine,
        onAddRules: (InsightRuleBatchPrefill p) => batch = p);
    await tester.tap(find.text('按应用 5'));
    await tester.pump();
    expect(find.text('已加规则'), findsOneWidget);

    await tester
        .longPress(find.byKey(const ValueKey<String>('app-app:com.chat')));
    await tester.pump();
    expect(find.text('已选 1 项'), findsWidgets);
    expect(find.textContaining('SkyLane 内部流量，不可加入规则'), findsOneWidget);
    expect(find.textContaining('局域网设备，不可加入规则'), findsOneWidget);
    expect(find.textContaining('未识别来源，不可加入规则'), findsOneWidget);
    for (final String key in <String>[
      'app-check-internal',
      'app-check-lan:192.168.1.8',
      'app-check-unknown:tun',
    ]) {
      expect(
        tester.widget<Checkbox>(find.byKey(ValueKey<String>(key))).onChanged,
        isNull,
        reason: key,
      );
    }

    // Hand-tick the already-added app; batch skips it.
    await tester.tap(find.byKey(const ValueKey<String>('app-app:com.video')));
    await tester.pump();
    expect(find.text('已选 2 项'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey<String>('insights-batch-add')));
    await pumpSteps(tester, 5);
    expect(batch, isNotNull);
    expect(batch!.packageNames, <String>['com.chat']);
    expect(batch!.domains, isEmpty);
    expect(find.textContaining('已跳过 1 项'), findsOneWidget);
    await pumpSteps(tester, 30);
  });

  testWidgets('已加 marking: suffix/keyword/regex/CIDR/disabled only',
      (tester) async {
    final EngineController engine = makeEngine(policies: <FlowPolicy>[
      policy(
          'p-suffix',
          FlowClass(
              id: 'c1', name: '后缀', domainSuffixes: <String>['suffix.com'])),
      policy(
          'p-keyword',
          FlowClass(
              id: 'c2', name: '关键词', domainKeywords: <String>['tracker'])),
      policy(
          'p-regex',
          FlowClass(
              id: 'c3',
              name: '正则',
              domainRegexes: <String>[r'^api\d+\.', '[invalid'])),
      policy(
          'p-cidr',
          FlowClass(
              id: 'c4', name: 'CIDR', ipCidrs: <String>['203.0.113.0/24'])),
      policy(
          'p-and',
          FlowClass(
            id: 'c5',
            name: 'AND多组',
            domains: <String>['and.example.com'],
            ports: <int>[443],
            logic: FlowLogic.and,
          )),
      policy(
          'p-invert',
          FlowClass(
            id: 'c6',
            name: '取反',
            domains: <String>['inv.example.com'],
            invert: true,
          )),
      policy(
          'p-ruleset',
          FlowClass(
              id: 'c7', name: '规则集', ruleSetTags: <String>['geosite-cn'])),
      policy('p-off',
          FlowClass(id: 'c8', name: '停用', domains: <String>['off.example.com']),
          enabled: false),
    ]);
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('1', 'www.suffix.com', '代理池', 9000),
        ev('2', 'evilsuffix.com', '代理池', 8000),
        ev('3', 'ads.tracker.io', '代理池', 7000),
        ev('4', 'api3.example.net', '代理池', 6000),
        ev('5', '', 'direct', 5000, destination: '203.0.113.9:443'),
        ev('6', '', 'direct', 4000, destination: '203.0.114.9:443'),
        ev('7', 'and.example.com', '代理池', 3000),
        ev('8', 'inv.example.com', '代理池', 2000),
        ev('9', 'off.example.com', '代理池', 1000),
      ],
    ));
    await pumpPage(tester, engine);
    await tester.tap(find.textContaining('显示更多'));
    await tester.pump();

    bool rowAdded(String host) => find
        .descendant(
          of: find.byKey(ValueKey<String>('dest-$host')),
          matching: find.text('已加规则'),
        )
        .evaluate()
        .isNotEmpty;
    expect(rowAdded('www.suffix.com'), isTrue);
    expect(rowAdded('evilsuffix.com'), isFalse);
    expect(rowAdded('ads.tracker.io'), isTrue);
    expect(rowAdded('api3.example.net'), isTrue);
    expect(rowAdded('203.0.113.9'), isTrue);
    expect(rowAdded('203.0.114.9'), isFalse);
    // AND multi-group / inverted / rule-set-only cannot be
    // determined, so they never mark.
    expect(rowAdded('and.example.com'), isFalse);
    expect(rowAdded('inv.example.com'), isFalse);
    expect(rowAdded('off.example.com'), isTrue);
    expect(find.text('已加规则'), findsNWidgets(5));
  });

  testWidgets('english, narrow, large text: bar + multi bar fit',
      (tester) async {
    final EngineController engine = makeEngine();
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'video.example.com', '代理池', 3000,
            packageName: 'com.video', appName: 'Video'),
        ev('b', 'cn.example.com', 'direct', 1000,
            packageName: 'com.cn', appName: 'CN App'),
        ev('c', 'mystery.example.com', '', 500),
      ],
    ));
    await pumpPage(
      tester,
      engine,
      size: const Size(320, 1800),
      textScale: 2.0,
      language: SkyLanguage.english,
      onAddRules: (_) {},
    );
    expect(find.text('Session route share'), findsOneWidget);
    expect(find.textContaining('recorded hits only'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // CI has no local CJK font, so rows render much taller and
    // this row starts below the fold; scroll it into view first
    // or the long-press misses and multi-select never opens.
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('dest-video.example.com')));
    await tester.pump();
    await tester.longPress(
        find.byKey(const ValueKey<String>('dest-video.example.com')));
    await tester.pump();
    expect(find.text('Add rules in batch'), findsOneWidget);
    expect(find.text('Select visible'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden: share bar + multi-select', (tester) async {
    final EngineController engine = makeEngine(policies: <FlowPolicy>[
      policy(
        'p-added',
        FlowClass(
          id: 'c-added',
          name: '已加',
          domains: <String>['added.example.com'],
          packageNames: <String>['com.video'],
        ),
      ),
    ]);
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
      <KernelConnectionEvent>[
        ev('a', 'video.example.com', '代理池', 3 * 1024 * 1024,
            packageName: 'com.video', appName: '视频'),
        ev('b', 'chat.example.com', '代理池', 1024 * 1024,
            packageName: 'com.chat', appName: '聊天'),
        ev('c', 'cn.example.com', 'direct', 1536 * 1024,
            packageName: 'com.cn', appName: '国内应用'),
        ev('d', 'added.example.com', '代理池', 512 * 1024),
        ev('e', 'mystery.example.com', '', 256 * 1024),
        ev('f', '', 'direct', 128 * 1024, destination: '192.168.1.5:80'),
      ],
    ));
    await pumpPage(tester, engine,
        size: const Size(390, 1100), onAddRules: (_) {});
    await tester
        .longPress(find.byKey(const ValueKey<String>('dest-chat.example.com')));
    await tester.pump();
    await tester
        .tap(find.byKey(const ValueKey<String>('dest-video.example.com')));
    await pumpSteps(tester, 5);
    // Golden PNGs are local-only (never pushed); compare only
    // where the local file exists, so CI and a fresh checkout
    // without the golden do not fail, same guard as probe_rules.
    if (Platform.environment['CI'] != 'true' &&
        File('test/goldens/insights_ratio_multi.png').existsSync()) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/insights_ratio_multi.png'),
      );
    }
  });
}
