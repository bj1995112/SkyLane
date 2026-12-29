/// Insights wiring (four-block redesign): status strip, session
/// destinations / live / closed connections, decision share bar +
/// per-policy/by-rule routing, and traffic history whose total
/// follows the in-card range.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/insights_page.dart';

ActiveConnection conn(
  String id,
  String domain,
  String destination,
  String outbound,
  int up,
  int down, {
  DateTime? since,
}) =>
    ActiveConnection(
      id: id,
      domain: domain,
      destination: destination,
      outbound: outbound,
      outboundType: 'selector',
      rule: '',
      network: 'tcp',
      uplinkBytes: up,
      downlinkBytes: down,
      since: since ?? DateTime(2026, 12, 28, 10),
    );

OutboundHits hit(
  String outbound,
  int connections,
  int up,
  int down, {
  String type = 'selector',
  String rule = '',
}) =>
    OutboundHits(
      outbound: outbound,
      outboundType: type,
      rule: rule,
      connections: connections,
      uplinkBytes: up,
      downlinkBytes: down,
    );

FlowPolicy policy(
  String id,
  String name, {
  FlowActionType action = FlowActionType.route,
  String? poolId,
  bool logHits = true,
}) =>
    FlowPolicy(
      id: id,
      name: name,
      flowClass: FlowClass(id: 'c-$id', name: '$name分类'),
      action: FlowAction(action),
      poolId: poolId,
      logHits: logHits,
    );

RoutingProfile profile() => RoutingProfile(
      id: 'p1',
      name: '测试方案',
      pools: <ExitPool>[
        ExitPool(id: 'pool-hk', name: '香港池'),
        ExitPool(id: 'pool-shared', name: '共用池'),
        ExitPool(id: 'pool-final', name: '兜底池'),
      ],
      policies: <FlowPolicy>[
        policy('pol-ai', 'AI', poolId: 'pool-hk'),
        policy('pol-video', '流媒体', poolId: 'pool-shared'),
        policy('pol-social', '社交', poolId: 'pool-shared'),
        policy('pol-cn', '国内直连', action: FlowActionType.direct),
        policy('pol-ads', '广告拦截', action: FlowActionType.reject),
        policy('pol-quiet', '静默策略', poolId: 'pool-final', logHits: false),
      ],
      finalPoolId: 'pool-final',
    );

void main() {
  group('aggregateDestinations', () {
    test('groups by domain, strips destination port, sorts by bytes', () {
      final List<DestinationTraffic> result =
          aggregateDestinations(<ActiveConnection>[
        conn('1', 'Example.COM', 'example.com:443', '香港池', 100, 900),
        conn('2', 'example.com', 'example.com:443', '香港池', 0, 1000),
        conn('3', '', '1.2.3.4:443', 'direct', 10, 20),
        conn('4', '', '1.2.3.4:8443', 'direct', 10, 20),
        conn('5', 'big.example.com', 'big.example.com:443', '共用池', 0, 5000),
        conn('6', '', '', '', 0, 0),
      ]);
      expect(result.map((DestinationTraffic d) => d.host), <String>[
        'big.example.com',
        'example.com',
        '1.2.3.4',
        '未知目标',
      ]);
      final DestinationTraffic example = result[1];
      expect(example.connections, 2);
      expect(example.uplinkBytes, 100);
      expect(example.downlinkBytes, 1900);
      expect(example.outbounds, <String>['香港池']);
      expect(result[2].connections, 2);
    });

    test('empty input stays empty', () {
      expect(aggregateDestinations(const <ActiveConnection>[]), isEmpty);
    });
  });

  group('decisionSlicesFromHits', () {
    test('buckets by outbound tag/type with real bytes and counts', () {
      final List<DecisionSliceData> slices =
          decisionSlicesFromHits(<OutboundHits>[
        hit('香港池', 3, 100, 900),
        hit('AI二跳', 1, 0, 1000),
        hit('direct', 5, 50, 50, type: 'direct'),
        hit('未知出口', 2, 0, 0, type: ''),
      ]);
      expect(
        slices.map((DecisionSliceData s) => (s.label, s.bytes, s.connections)),
        <(String, int, int)>[
          ('走代理', 2000, 4),
          ('直连', 100, 5),
          ('未知出口', 0, 2),
        ],
      );
    });

    test('no hits means no slices (never policy counts)', () {
      expect(decisionSlicesFromHits(const <OutboundHits>[]), isEmpty);
    });
  });

  group('policyTrafficRows', () {
    test('attributes sole-pool, second-hop and sole-direct hits', () {
      final List<PolicyTrafficRow> rows = policyTrafficRows(
        <OutboundHits>[
          hit('香港池', 2, 100, 900, rule: 'rule_set=ai'),
          hit('direct', 4, 10, 90, type: 'direct'),
        ],
        profile(),
      );
      final PolicyTrafficRow ai =
          rows.firstWhere((PolicyTrafficRow r) => r.title == 'AI');
      expect(ai.kind, PolicyTrafficKind.policy);
      expect(ai.totalBytes, 1000);
      expect(ai.connections, 2);
      final PolicyTrafficRow cn =
          rows.firstWhere((PolicyTrafficRow r) => r.title == '国内直连');
      expect(cn.kind, PolicyTrafficKind.policy);
      expect(cn.totalBytes, 100);
    });

    test('shared pool and final pool stay merged, not split', () {
      final List<PolicyTrafficRow> rows = policyTrafficRows(
        <OutboundHits>[
          hit('共用池', 6, 0, 600),
          hit('兜底池', 1, 0, 50),
        ],
        profile(),
      );
      final PolicyTrafficRow shared =
          rows.firstWhere((PolicyTrafficRow r) => r.title == '出口「共用池」');
      expect(shared.kind, PolicyTrafficKind.shared);
      expect(shared.subtitle, contains('流媒体'));
      expect(shared.subtitle, contains('社交'));
      expect(shared.subtitle, contains('无法拆分'));
      // Policies named in the shared row get no duplicate zero row.
      expect(rows.where((PolicyTrafficRow r) => r.title == '流媒体'), isEmpty);
      expect(rows.where((PolicyTrafficRow r) => r.title == '社交'), isEmpty);
      // Final pool also carries fallback traffic: merged even though
      // only one (logHits-off) policy binds it.
      final PolicyTrafficRow fin =
          rows.firstWhere((PolicyTrafficRow r) => r.title == '出口「兜底池」');
      expect(fin.kind, PolicyTrafficKind.shared);
      expect(fin.subtitle, contains('兜底流量'));
    });

    test('unmatched outbound and zero rows are explicit', () {
      final List<PolicyTrafficRow> rows = policyTrafficRows(
        <OutboundHits>[hit('某节点', 1, 5, 5, type: 'vless')],
        profile(),
      );
      final PolicyTrafficRow unmatched = rows.first;
      expect(unmatched.kind, PolicyTrafficKind.unmatched);
      expect(unmatched.title, '出口「某节点」');
      final PolicyTrafficRow ads =
          rows.firstWhere((PolicyTrafficRow r) => r.title == '广告拦截');
      expect(ads.kind, PolicyTrafficKind.zero);
      expect(ads.hasHits, isFalse);
      final PolicyTrafficRow quiet =
          rows.firstWhere((PolicyTrafficRow r) => r.title == '静默策略');
      expect(quiet.logHitsOff, isTrue);
      expect(quiet.subtitle, contains('已关闭记录命中'));
    });

    test('second-hop tag attributes to its policy; dedup suffix maps pool', () {
      final List<PolicyTrafficRow> rows = policyTrafficRows(
        <OutboundHits>[
          hit('流媒体二跳', 1, 0, 300),
          hit('香港池 #2', 1, 0, 200),
        ],
        profile(),
      );
      expect(
        rows.firstWhere((PolicyTrafficRow r) => r.title == '流媒体').kind,
        PolicyTrafficKind.policy,
      );
      expect(
        rows.firstWhere((PolicyTrafficRow r) => r.title == 'AI').totalBytes,
        200,
      );
    });
  });

  group('InsightsPage wiring', () {
    KernelConnectionEvent ev(
      int type,
      String id,
      String domain,
      String outbound,
      int up,
      int down,
    ) =>
        KernelConnectionEvent(
          type: type,
          id: id,
          uplinkDelta: up,
          downlinkDelta: down,
          outbound: outbound,
          outboundType: outbound == 'direct' ? 'direct' : 'selector',
          rule: '',
          domain: domain,
          destination: '$domain:443',
          network: 'tcp',
        );

    Future<void> pumpPage(WidgetTester tester, EngineController engine) async {
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(body: InsightsPage(engine: engine)),
        ),
      );
      await tester.pump();
    }

    testWidgets('empty state is honest, no invented rows', (tester) async {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      await pumpPage(tester, engine);
      // Block 1 + 2 + 3 empty states.
      expect(find.text('现在怎么样'), findsOneWidget);
      // Three layers: no 已关闭 tab (merged into 连接 status
      // filter); routing + history start collapsed.
      expect(find.textContaining('已关闭 0'), findsNothing);
      expect(find.text('展开'), findsNWidgets(2));
      expect(find.text('暂无目的地数据'), findsOneWidget);
      expect(find.text('暂无命中数据'), findsOneWidget);
      expect(find.textContaining('暂无去向数据'), findsOneWidget);
      await tester.tap(find.text('连接 0'));
      await tester.pump();
      expect(find.text('暂无连接明细'), findsOneWidget);
      await tester.tap(find.textContaining('筛选：活跃'));
      await tester.pump();
      await tester.tap(find.text('已关闭'));
      await tester.pump();
      expect(find.text('暂无已关闭连接'), findsOneWidget);
      await tester.tap(find.text('目的地 0'));
      await tester.pump();
      // Layer 3 history is collapsed; expand, then the headline
      // total follows the in-card range.
      await tester.scrollUntilVisible(find.text('流量历史'), 300,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('展开').last);
      await tester.pump();
      await tester.scrollUntilVisible(find.text('今日流量'), 300,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('今日流量'), findsOneWidget);
      await tester.tap(find.text('7 天'));
      await tester.pump();
      expect(find.text('近 7 天流量'), findsOneWidget);
      await tester.tap(find.text('30 天'));
      await tester.pump();
      expect(find.text('近 30 天流量'), findsOneWidget);
    });

    testWidgets('live connections and hits render across the three layers',
        (tester) async {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      final String poolName = engine.profile.pools.first.name;
      engine.debugIngestKernelEvent(
        KernelConnectionsEvent(<KernelConnectionEvent>[
          ev(0, 'a', 'video.example.com', poolName, 1024, 10240),
          ev(0, 'b', 'video.example.com', poolName, 0, 2048),
          ev(0, 'c', 'cn.example.com', 'direct', 512, 512),
        ]),
      );
      await pumpPage(tester, engine);
      // Session destinations aggregated by host.
      expect(find.text('video.example.com'), findsWidgets);
      expect(find.textContaining('本次 2 条连接'), findsOneWidget);
      expect(find.text('cn.example.com'), findsWidgets);
      // Decision share bar is hit-weighted, session scope; the
      // routing layer is collapsed until expanded.
      await tester.scrollUntilVisible(find.text('本次会话去向'), 300,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('展开').first);
      await tester.pump();
      await tester.scrollUntilVisible(find.textContaining('决策占比'), 300,
          scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('决策占比 · 按流量加权'), findsOneWidget);
      expect(find.textContaining('走代理'), findsWidgets);
      expect(find.textContaining('直连'), findsWidgets);
      // By-policy is the default routing view; by-rule is a toggle
      // inside the same card (no separate rule-ranking card).
      expect(find.text('按策略'), findsOneWidget);
      await tester.tap(find.text('按规则'));
      await tester.pump();
      expect(find.text('未标注规则'), findsOneWidget);
    });

    testWidgets('destination survives close; closed list keeps the route',
        (tester) async {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      final String poolName = engine.profile.pools.first.name;
      engine.debugIngestKernelEvent(
        KernelConnectionsEvent(<KernelConnectionEvent>[
          ev(0, 'a', 'gone.example.com', poolName, 100, 900),
          ev(2, 'a', 'gone.example.com', poolName, 0, 100),
        ]),
      );
      await pumpPage(tester, engine);
      // Session cumulative: still ranked after closing, 0 live.
      expect(find.text('gone.example.com'), findsWidgets);
      expect(find.textContaining('活跃 0'), findsOneWidget);
      expect(engine.sessionDestinations.single.totalBytes, 1100);
      expect(engine.recentClosedConnections.single.totalBytes, 1100);
      await tester.tap(find.text('连接 0'));
      await tester.pump();
      await tester.tap(find.textContaining('筛选：活跃'));
      await tester.pump();
      await tester.tap(find.text('已关闭'));
      await tester.pump();
      expect(find.text('gone.example.com'), findsWidgets);
      expect(find.textContaining('关闭 · 持续'), findsOneWidget);
    });
  });
}
