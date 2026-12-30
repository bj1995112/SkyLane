import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/ui/pages/insights_page.dart';

OutboundHits hit(String outbound, String rule, int conns, int bytes) =>
    OutboundHits(
      outbound: outbound,
      outboundType: outbound == 'direct' ? 'direct' : 'selector',
      rule: rule,
      connections: conns,
      uplinkBytes: bytes ~/ 4,
      downlinkBytes: bytes - bytes ~/ 4,
    );

void main() {
  group('exitSlicesFromHits', () {
    test('aggregates by outbound, busiest first, merges tail', () {
      final List<ExitSliceData> slices = exitSlicesFromHits(<OutboundHits>[
        hit('池A', 'r1', 2, 1000),
        hit('池A', 'r2', 1, 500),
        hit('direct', '', 3, 300),
        hit('', '', 1, 100),
        hit('池B', '', 1, 200),
        hit('池C', '', 1, 150),
        hit('池D', '', 1, 120),
        hit('池E', '', 1, 110),
      ]);
      expect(slices.first.label, '池A');
      expect(slices.first.bytes, 1500);
      expect(slices.length, 6);
      expect(slices.last.label, startsWith('其他'));
    });

    test('empty hits give empty slices', () {
      expect(exitSlicesFromHits(const <OutboundHits>[]), isEmpty);
    });
  });

  group('ruleRankingFromHits', () {
    test('aggregates by rule, unlabelled grouped not dropped', () {
      final List<RuleHitData> rules = ruleRankingFromHits(<OutboundHits>[
        hit('池A', 'geosite-cn', 2, 1000),
        hit('direct', 'geosite-cn', 1, 500),
        hit('池A', '', 4, 200),
        hit('池B', 'ads', 1, 50),
      ]);
      expect(rules.first.rule, 'geosite-cn');
      expect(rules.first.bytes, 1500);
      expect(rules.map((RuleHitData r) => r.rule), contains('未标注规则'));
    });
  });

  group('splitDestination', () {
    test('ipv4, ipv6, no port', () {
      expect(splitDestination('1.2.3.4:443'), ('1.2.3.4', '443'));
      expect(splitDestination('[2409::1]:80'), ('2409::1', '80'));
      expect(splitDestination('example.com'), ('example.com', ''));
      expect(splitDestination(''), ('', ''));
    });
  });

  testWidgets('destination tap lists connections, tap opens detail',
      (tester) async {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    final String poolName = engine.profile.pools.first.name;
    engine.debugIngestKernelEvent(
      KernelConnectionsEvent(<KernelConnectionEvent>[
        KernelConnectionEvent(
          type: 0,
          id: 'c1',
          uplinkDelta: 100,
          downlinkDelta: 900,
          outbound: poolName,
          outboundType: 'selector',
          rule: 'geosite-cn',
          domain: 'video.example.com',
          destination: '1.2.3.4:443',
          network: 'tcp',
        ),
      ]),
    );
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: InsightsPage(engine: engine)),
    ));
    await tester.pump();
    await tester.tap(find.text('video.example.com').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('本次 1 条'), findsOneWidget);
    expect(find.text('加入规则'), findsOneWidget);
    await tester.tap(find.text('video.example.com').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('连接详情'), findsOneWidget);
    await tester.tap(find.text('高级信息').last);
    await tester.pumpAndSettle();
    expect(find.text('1.2.3.4'), findsOneWidget);
    expect(find.text('443'), findsOneWidget);
    expect(find.textContaining('TCP'), findsWidgets);
    // No source fields on the event: labelled 未识别， never guessed.
    expect(find.textContaining('未识别来源（入口与进程信息均未上报）'), findsOneWidget);
  });
}
