import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/ui/widgets/pool_card.dart';

/// Unified attribute judgment + assembly: one fixed order
/// （角色 → 处置 → 归属 → 模式 → 状态）, one fact said once,
/// and the home default-exit card rewords only the role
/// label — the same pool's other attributes are identical
/// on 首页 and 代理/策略.
void main() {
  Future<BuildContext> pumpContext(WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(builder: (BuildContext c) {
        ctx = c;
        return const SizedBox();
      }),
    ));
    return ctx;
  }

  List<String> labels(List<CardBadge> badges) =>
      badges.map((CardBadge b) => b.label).toList();

  FlowPolicy policy(String id, String? poolId,
          {FlowAction action = const FlowAction.route(),
          String? pin,
          bool enabled = true}) =>
      FlowPolicy(
        id: id,
        name: id,
        flowClass: FlowClass(id: 'cls-$id', name: id),
        action: action,
        poolId: poolId,
        selectedNodeId: pin,
        enabled: enabled,
      );

  testWidgets('pool badges: 角色→归属→模式→状态 fixed order',
      (WidgetTester tester) async {
    final BuildContext ctx = await pumpContext(tester);
    // Default-exit shared smart pool bound by two rules.
    final ExitPool shared = ExitPool(
      id: 'pool-shared',
      name: '共用池',
      includeAll: true,
      selectorType: SelectorType.smart,
    );
    final RoutingProfile profile = RoutingProfile(
      id: 'p1',
      name: '测试',
      pools: <ExitPool>[shared],
      policies: <FlowPolicy>[policy('a', shared.id), policy('b', shared.id)],
      finalPoolId: shared.id,
    );
    expect(
      labels(PoolAttributes.of(ctx, pool: shared, profile: profile).badges),
      <String>['兜底', '共用 · 2条', '智能'],
    );

    // Unused shared pool: 状态 （未被使用） last, after 模式.
    final ExitPool idle = ExitPool(
      id: 'pool-idle',
      name: '闲置池',
      includeAll: true,
      selectorType: SelectorType.loadBalance,
    );
    final RoutingProfile idleProfile = RoutingProfile(
      id: 'p2',
      name: '测试',
      pools: <ExitPool>[idle],
    );
    final PoolAttributes idleAttrs =
        PoolAttributes.of(ctx, pool: idle, profile: idleProfile);
    expect(labels(idleAttrs.badges), <String>['共用 · 0条', '负载均衡', '未被使用']);
    expect(idleAttrs.unused, isTrue);

    // Dedicated chain pool: 专属 ownership, 代理链 mode.
    final ExitPool chain = ExitPool(
      id: 'pool-chain',
      name: '链池',
      chainNodeIds: const <String>['n1', 'n2'],
      generatedByRule: true,
      originRuleId: 'a',
    );
    expect(
      labels(PoolAttributes.of(ctx, pool: chain, profile: profile).badges),
      <String>['专属', '代理链'],
    );

    // Every selector mode keeps its short label in the mode slot.
    for (final (SelectorType type, String label) in <(SelectorType, String)>[
      (SelectorType.auto, '自动'),
      (SelectorType.smart, '智能'),
      (SelectorType.manual, '手动'),
      (SelectorType.failover, '故障转移'),
      (SelectorType.loadBalance, '负载均衡'),
    ]) {
      final ExitPool pool = ExitPool(
          id: 'pool-${type.name}',
          name: '池',
          includeAll: true,
          selectorType: type);
      expect(PoolAttributes.of(ctx, pool: pool).modeLabel, label);
      expect(labels(PoolAttributes.of(ctx, pool: pool).badges).last, label);
    }
  });

  testWidgets('home default exit rewords only the role label',
      (WidgetTester tester) async {
    final BuildContext ctx = await pumpContext(tester);
    final ExitPool pool = ExitPool(
      id: 'pool-final',
      name: '兜底池',
      includeAll: true,
      selectorType: SelectorType.failover,
    );
    final RoutingProfile profile = RoutingProfile(
      id: 'p1',
      name: '测试',
      pools: <ExitPool>[pool],
      policies: <FlowPolicy>[policy('a', pool.id)],
      finalPoolId: pool.id,
    );
    PoolCardFields fields(PoolRoleWording wording) => PoolCardFields.forPool(
          ctx,
          pool: pool,
          currentName: '日本01',
          memberCount: 3,
          healthyCount: 3,
          profile: profile,
          timingLine: '08:00 已测',
          regionCode: 'JP',
          latencyText: '60 ms',
          latencyColor: Colors.green,
          roleWording: wording,
        );
    // 代理/策略 wording vs 首页 wording: identical except the
    // role badge — same pool, same attributes, said once.
    expect(labels(fields(PoolRoleWording.fallback).badges),
        <String>['兜底', '共用 · 1条', '故障转移']);
    expect(labels(fields(PoolRoleWording.defaultExit).badges),
        <String>['默认出口', '共用 · 1条', '故障转移']);

    // final-direct: the stored final pool is not the default
    // exit; the home card says 默认直连， other surfaces say
    // no role at all — never both, never 兜底 + 默认直连.
    final RoutingProfile directProfile = RoutingProfile(
      id: 'p2',
      name: '测试',
      pools: <ExitPool>[pool],
      policies: <FlowPolicy>[policy('a', pool.id)],
      finalPoolId: pool.id,
      finalDirect: true,
    );
    expect(
      labels(PoolAttributes.of(ctx,
              pool: pool,
              profile: directProfile,
              roleWording: PoolRoleWording.defaultExit)
          .badges),
      <String>['默认直连', '共用 · 1条', '故障转移'],
    );
    expect(
      labels(PoolAttributes.of(ctx, pool: pool, profile: directProfile)
          .badges),
      <String>['共用 · 1条', '故障转移'],
    );
  });

  testWidgets('policy badges: 角色→处置→归属, disposition per action',
      (WidgetTester tester) async {
    final BuildContext ctx = await pumpContext(tester);
    final ExitPool shared =
        ExitPool(id: 'pool-shared', name: '共用池', includeAll: true);
    final ExitPool dedicated = ExitPool(
      id: 'pool-dedicated',
      name: '专属池',
      includeAll: true,
      generatedByRule: true,
      originRuleId: 'a',
    );
    final RoutingProfile profile = RoutingProfile(
      id: 'p1',
      name: '测试',
      pools: <ExitPool>[shared, dedicated],
      policies: <FlowPolicy>[policy('a', shared.id), policy('b', shared.id)],
      finalPoolId: shared.id,
    );
    List<String> badges(FlowPolicy p,
            {bool catchAll = false, bool effectivePin = false}) =>
        labels(policyAttributeBadges(ctx,
            policy: p,
            profile: profile,
            catchAll: catchAll,
            effectivePin: effectivePin));

    // Bound to the default-exit pool: 兜底 role, then 代理
    // disposition, then the pool's shared ownership — the
    // same 共用·N条 the pool card itself shows.
    expect(badges(policy('a', shared.id)),
        <String>['兜底', '代理', '共用 · 2条']);
    expect(
      labels(PoolAttributes.of(ctx, pool: shared, profile: profile).badges),
      contains('共用 · 2条'),
    );
    // Catch-all rule on a dedicated pool.
    expect(badges(policy('c', dedicated.id), catchAll: true),
        <String>['兜底', '代理', '专属']);
    // Effective single-node pin: 单一 ownership.
    expect(badges(policy('d', shared.id, pin: 'n1'), effectivePin: true),
        <String>['兜底', '代理', '单一']);
    // Direct / block / DNS: disposition only, no ownership.
    expect(
        badges(policy('e', null, action: const FlowAction.direct())),
        <String>['直连']);
    expect(badges(policy('f', null, action: const FlowAction.block())),
        <String>['拦截']);
    expect(badges(policy('g', null, action: const FlowAction.reject())),
        <String>['拦截']);
    expect(badges(policy('h', null, action: const FlowAction.dns())),
        <String>['DNS']);
  });

  testWidgets('single + subscription badges share the fixed order',
      (WidgetTester tester) async {
    final BuildContext ctx = await pumpContext(tester);
    expect(labels(singleAttributeBadges(ctx, policyEnabled: true)),
        <String>['单一', '手动']);
    expect(labels(singleAttributeBadges(ctx, policyEnabled: false)),
        <String>['单一', '手动', '规则已关闭']);

    // 处置 代理拉取 → 归属 含策略 → 格式.
    expect(
      labels(subscriptionAttributeBadges(
          containsStrategy: true, fetchViaProxy: true, formatLabel: 'Clash')),
      <String>['代理拉取', '含策略', 'Clash'],
    );
    expect(
      labels(subscriptionAttributeBadges(
          containsStrategy: false,
          fetchViaProxy: false,
          formatLabel: 'sing-box')),
      <String>['不含策略', 'sing-box'],
    );
  });

  test('assembly sorts by slot and says each fact once', () {
    // Deliberately shuffled, with the role fact stated two
    // ways and the status repeated: first per fact wins.
    final List<CardBadge> badges =
        assembleCardAttributeBadges(<CardAttribute?>[
      const CardAttribute(CardAttributeSlot.status, '未被使用', Colors.orange,
          fact: 'status:unused'),
      const CardAttribute(CardAttributeSlot.mode, '自动', Colors.blue,
          fact: 'mode'),
      const CardAttribute(CardAttributeSlot.role, '兜底', Colors.orange,
          fact: 'role'),
      const CardAttribute(CardAttributeSlot.role, '默认出口', Colors.orange,
          fact: 'role'),
      const CardAttribute(CardAttributeSlot.ownership, '共用 · 1条', Colors.grey,
          fact: 'ownership'),
      const CardAttribute(CardAttributeSlot.status, '未被使用', Colors.orange,
          fact: 'status:unused'),
      null,
      const CardAttribute(CardAttributeSlot.disposition, '代理', Colors.indigo,
          fact: 'disposition'),
      // Same label under another fact is still a repeat.
      const CardAttribute(CardAttributeSlot.mode, '自动', Colors.blue,
          fact: 'mode-again'),
    ]);
    expect(labels(badges), <String>['兜底', '代理', '共用 · 1条', '自动', '未被使用']);
  });
}
