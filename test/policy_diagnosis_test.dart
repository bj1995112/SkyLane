/// 命中诊断: per-policy hit / shared / zero / disabled /
/// log-hits-off / unverifiable classification, plus the strategy
/// page actions (enable, turn recording on, filters).
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/policy_diagnosis.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/strategy_page.dart';

FlowPolicy policy(
  String id,
  String name, {
  FlowActionType action = FlowActionType.route,
  String? poolId,
  bool enabled = true,
  bool logHits = true,
}) =>
    FlowPolicy(
      id: id,
      name: name,
      flowClass: FlowClass(id: 'c-$id', name: '$name分类'),
      action: FlowAction(action),
      poolId: poolId,
      enabled: enabled,
      logHits: logHits,
    );

RoutingProfile profile() => RoutingProfile(
      id: 'p1',
      name: '测试方案',
      pools: <ExitPool>[
        ExitPool(id: 'pool-hk', name: '香港池'),
        ExitPool(id: 'pool-shared', name: '共用池'),
      ],
      finalPoolId: 'pool-shared',
      policies: <FlowPolicy>[
        policy('ai', 'AI', poolId: 'pool-hk'),
        policy('video', '流媒体', poolId: 'pool-shared'),
        policy('social', '社交', poolId: 'pool-shared'),
        policy('cn', '国内', action: FlowActionType.direct),
        policy('ads', '广告', action: FlowActionType.reject),
        policy('off', '停用策略', poolId: 'pool-hk', enabled: false),
        policy('quiet', '未记录策略', action: FlowActionType.direct, logHits: false),
      ],
    );

OutboundHits hit(String outbound, int conns, int bytes) => OutboundHits(
      outbound: outbound,
      outboundType: outbound == 'direct' ? 'direct' : 'selector',
      rule: '',
      connections: conns,
      uplinkBytes: 0,
      downlinkBytes: bytes,
    );

void main() {
  group('diagnosePolicies', () {
    test('classifies hit/shared/zero/unverifiable/disabled', () {
      final List<PolicyDiagnosis> diags = diagnosePolicies(
        profile(),
        <OutboundHits>[hit('香港池', 3, 3000), hit('共用池', 2, 2000)],
      );
      PolicyDiagnosisKind kindOf(String id) =>
          diags.firstWhere((d) => d.policy.id == id).kind;
      // 香港池 also bound by the disabled policy -> shared.
      expect(kindOf('ai'), PolicyDiagnosisKind.sharedHit);
      expect(kindOf('video'), PolicyDiagnosisKind.sharedHit);
      expect(kindOf('social'), PolicyDiagnosisKind.sharedHit);
      expect(kindOf('cn'), PolicyDiagnosisKind.sharedZero);
      expect(kindOf('ads'), PolicyDiagnosisKind.unverifiable);
      expect(kindOf('off'), PolicyDiagnosisKind.disabled);
      // direct group: cn records, quiet does not -> not logHitsOff.
      expect(kindOf('quiet'), PolicyDiagnosisKind.sharedZero);
      final PolicyDiagnosis ai = diags.firstWhere((d) => d.policy.id == 'ai');
      expect(ai.connections, 3);
      expect(ai.sharedWith, contains('停用策略'));
      expect(ai.reason, contains('无法拆'));
    });

    test('sole policy hit and log-hits-off are explicit', () {
      final RoutingProfile p = RoutingProfile(
        id: 'p2',
        name: 'x',
        pools: <ExitPool>[ExitPool(id: 'pool-hk', name: '香港池')],
        policies: <FlowPolicy>[
          policy('ai', 'AI', poolId: 'pool-hk'),
          policy('quiet', '未记录', action: FlowActionType.direct, logHits: false),
          policy('never', '没流量', poolId: 'pool-hk'),
        ],
      );
      // 香港池 shared by ai+never; remove never for sole-hit check.
      final RoutingProfile sole = RoutingProfile(
        id: 'p3',
        name: 'x',
        pools: p.pools,
        policies: <FlowPolicy>[p.policies[0], p.policies[1]],
      );
      final List<PolicyDiagnosis> diags =
          diagnosePolicies(sole, <OutboundHits>[hit('香港池', 1, 100)]);
      expect(diags[0].kind, PolicyDiagnosisKind.hit);
      expect(diags[1].kind, PolicyDiagnosisKind.logHitsOff);
      expect(diags[1].reason, contains('记录命中'));
      expect(diags[1].needsAttention, isTrue);
    });

    test('zero reason mentions earlier policies', () {
      final List<PolicyDiagnosis> diags =
          diagnosePolicies(profile(), const <OutboundHits>[]);
      final PolicyDiagnosis cn = diags.firstWhere((d) => d.policy.id == 'cn');
      expect(cn.earlierPolicies, greaterThan(0));
      expect(cn.reason, contains('靠前'));
    });
  });

  testWidgets('diagnosis page filters and fixes log-hits-off', (tester) async {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    // Turn recording off for every direct policy (the default
    // profile's shared 'direct' outbound) so the diagnosis offers
    // the one-tap fix.
    engine.applyProfile(engine.profile.copyWith(policies: <FlowPolicy>[
      for (final FlowPolicy p in engine.profile.policies)
        if (p.action.type == FlowActionType.direct)
          p.copyWith(logHits: false)
        else
          p,
    ]));
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: StrategyPage(engine: engine, initialSubPage: '命中分析'),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    // 不自绘重复标题：分区头/分段已命名，卡内无「命中诊断」。
    expect(find.text('命中诊断'), findsNothing);
    expect(find.textContaining('需关注'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey<String>('diag-filter-需关注')));
    await tester.pump(const Duration(milliseconds: 300));
    final Finder fix = find.text('开启记录命中').first;
    await tester.scrollUntilVisible(fix, 300,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(fix);
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      engine.profile.policies
          .where((p) => p.action.type == FlowActionType.direct)
          .any((p) => p.logHits),
      isTrue,
    );
  });

  testWidgets(
      'diagnosis trace entry switches the inner segment, '
      'no second route', (tester) async {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    tester.view.physicalSize = const Size(900, 3600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: StrategyPage(engine: engine, initialSubPage: '诊断'),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey<String>('strategy-diag-命中分析')),
        findsOneWidget);
    expect(find.text('命中诊断'), findsNothing);
    final Finder trace = find.text('去链路追踪验证').first;
    await tester.scrollUntilVisible(trace, 300,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(trace);
    await tester.pump(const Duration(milliseconds: 400));
    // 仍在诊断分区内（分段切到链路追踪），不另开子页：
    // 无独立链路追踪分区模板（返回链是诊断子页本身的）。
    expect(find.byKey(const ValueKey<String>('strategy-section-template-链路追踪')),
        findsNothing);
    expect(find.byKey(const ValueKey<String>('strategy-diag-链路追踪')),
        findsOneWidget);
    expect(find.textContaining('勾选才参与测试'), findsOneWidget);
  });

  testWidgets('hit events flow into diagnosis counts', (tester) async {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    const String poolName = 'direct';
    engine.debugIngestKernelEvent(
      KernelConnectionsEvent(<KernelConnectionEvent>[
        KernelConnectionEvent(
          type: 0,
          id: 'a',
          uplinkDelta: 10,
          downlinkDelta: 990,
          outbound: poolName,
          outboundType: 'direct',
          rule: '',
          domain: 'x.example.com',
          destination: 'x.example.com:443',
          network: 'tcp',
        ),
      ]),
    );
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: StrategyPage(engine: engine, initialSubPage: '命中分析'),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('上次会话口径'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('1 连接').first, 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('1 连接'), findsWidgets);
  });
}
