/// 共用池规则剥离：每条规则单独剥离为专属克隆（复制成员/模式、
/// 可编辑）或单一节点，原共用池与其它规则不变；整池改专属已禁用。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';

/// 富定义的共用池：剥离克隆必须整份复制成员口径与模式。
ExitPool _shared() => ExitPool(
      id: 'pool-shared',
      name: '共用池',
      nodeIds: const <String>['hk1', 'jp1'],
      regionFilter: const <String>['HK'],
      excludedNodeIds: const <String>['us1'],
      sourceSubscriptionIds: const <String>['sub1'],
      protocolFilter: const <String>['vless'],
      nameKeywords: const <String>['专线'],
      nameExcludeKeywords: const <String>['倍率'],
      excludeMultiplierAbove: 2.0,
      includeDirect: true,
      selectorType: SelectorType.manual,
      selectedNodeId: 'hk1',
      sourceSubscriptionId: 'sub1',
      urltestUrl: 'https://probe.example.com/generate_204',
      showOnHome: false,
    );

ExitPool _proxy() => ExitPool(
      id: 'pool-proxy',
      name: 'Proxy',
      nodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.auto,
    );

FlowPolicy _rule(
  String id, {
  String? poolId = 'pool-shared',
  bool sharedExit = true,
  bool enabled = true,
  FlowAction action = const FlowAction.route(),
  String? pin,
  String? fallbackPoolId,
  List<ChainHop>? chainHops,
}) =>
    FlowPolicy(
      id: id,
      name: switch (id) {
        'a' => '甲',
        'b' => '乙',
        'c' => '丙',
        _ => id,
      },
      flowClass: FlowClass(
        id: 'class-$id',
        name: id,
        domainSuffixes: <String>['$id.example'],
      ),
      action: action,
      poolId: poolId,
      enabled: enabled,
      sharedExit: sharedExit,
      fallbackPoolId: fallbackPoolId,
      chainHops: chainHops,
      selectorType: pin == null ? SelectorType.auto : SelectorType.manual,
      selectedNodeId: pin,
    );

RoutingProfile _profile(
  List<FlowPolicy> policies, {
  List<ExitPool>? pools,
  String? finalPoolId = 'pool-proxy',
}) =>
    RoutingProfile(
      id: 'p',
      name: 'p',
      pools: pools ?? <ExitPool>[_proxy(), _shared()],
      policies: policies,
      finalPoolId: finalPoolId,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  EngineController engineFor(RoutingProfile profile) {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(profile);
    return engine;
  }

  FlowPolicy policyOf(EngineController engine, String id) =>
      engine.profile.policies.firstWhere((FlowPolicy p) => p.id == id);

  String profileJson(EngineController engine) =>
      jsonEncode(engine.profile.toJson());

  String sharedJson(EngineController engine) =>
      jsonEncode(engine.profile.poolById('pool-shared')!.toJson());

  test('剥离为专属：复制成员口径/模式/pin，原池与其它规则不变', () {
    final EngineController engine = engineFor(_profile(<FlowPolicy>[
      _rule('a'),
      _rule('b'),
      _rule('c'),
    ]));
    final String sharedBefore = sharedJson(engine);
    final int poolCountBefore = engine.profile.pools.length;

    expect(engine.detachPolicyFromSharedPool('a'), isTrue);

    final FlowPolicy a = policyOf(engine, 'a');
    expect(a.sharedExit, isFalse);
    expect(a.hasDirectPin, isFalse);
    expect(a.poolId, isNot('pool-shared'));
    final ExitPool clone = engine.profile.poolById(a.poolId)!;
    expect(isDedicatedPoolForRule(clone, 'a'), isTrue);
    expect(clone.originPoolId, 'pool-shared');
    expect(clone.name, '甲');
    // 成员口径整份复制。
    expect(clone.nodeIds, <String>['hk1', 'jp1']);
    expect(clone.regionFilter, <String>['HK']);
    expect(clone.excludedNodeIds, <String>['us1']);
    expect(clone.sourceSubscriptionIds, <String>['sub1']);
    expect(clone.protocolFilter, <String>['vless']);
    expect(clone.nameKeywords, <String>['专线']);
    expect(clone.nameExcludeKeywords, <String>['倍率']);
    expect(clone.excludeMultiplierAbove, 2.0);
    expect(clone.includeDirect, isTrue);
    // 模式与手动 pin 复制，出口定义在剥离当下不变。
    expect(clone.selectorType, SelectorType.manual);
    expect(clone.selectedNodeId, 'hk1');
    expect(clone.urltestUrl, 'https://probe.example.com/generate_204');
    // 克隆不是订阅所有的池：订阅更新不能覆盖它。
    expect(clone.sourceSubscriptionId, isNull);
    // 原池不变（整份 JSON 一致），仍是共用池。
    expect(sharedJson(engine), sharedBefore);
    expect(engine.profile.poolById('pool-shared')!.isDedicatedPool, isFalse);
    expect(engine.profile.pools, hasLength(poolCountBefore + 1));
    // 其它规则仍共用原池，默认出口不动。
    for (final String id in <String>['b', 'c']) {
      expect(policyOf(engine, id).poolId, 'pool-shared');
      expect(policyOf(engine, id).sharedExit, isTrue);
    }
    expect(engine.profile.finalPoolId, 'pool-proxy');
  });

  test('剥离后专属克隆可编辑：改成员/模式只动自己，不动原池与他人', () {
    final EngineController engine =
        engineFor(_profile(<FlowPolicy>[_rule('a'), _rule('b')]));
    final String sharedBefore = sharedJson(engine);
    expect(engine.detachPolicyFromSharedPool('a'), isTrue);
    final String cloneId = policyOf(engine, 'a').poolId!;

    engine.upsertPool(engine.profile
        .poolById(cloneId)!
        .copyWith(nodeIds: const <String>['jp1']));
    engine.setPoolSelector(cloneId,
        selectorType: SelectorType.auto, selectedNodeId: 'jp1');

    final ExitPool clone = engine.profile.poolById(cloneId)!;
    expect(clone.nodeIds, <String>['jp1']);
    expect(clone.selectorType, SelectorType.auto);
    expect(sharedJson(engine), sharedBefore);
    expect(policyOf(engine, 'b').poolId, 'pool-shared');
    expect(policyOf(engine, 'b').sharedExit, isTrue);
  });

  test('每条规则可逐条剥离：各得独立克隆，原池仍在且不变', () {
    final EngineController engine = engineFor(_profile(<FlowPolicy>[
      _rule('a'),
      _rule('b'),
      _rule('c'),
    ]));
    final String sharedBefore = sharedJson(engine);

    for (final String id in <String>['a', 'b', 'c']) {
      expect(engine.detachPolicyFromSharedPool(id), isTrue, reason: id);
    }

    final Set<String> cloneIds = <String>{
      for (final String id in <String>['a', 'b', 'c'])
        policyOf(engine, id).poolId!,
    };
    expect(cloneIds, hasLength(3));
    expect(cloneIds, isNot(contains('pool-shared')));
    for (final String id in <String>['a', 'b', 'c']) {
      expect(policyOf(engine, id).sharedExit, isFalse);
      expect(
        isDedicatedPoolForRule(
            engine.profile.poolById(policyOf(engine, id).poolId)!, id),
        isTrue,
      );
    }
    expect(sharedJson(engine), sharedBefore);
    expect(engine.profile.poolById('pool-shared')!.isDedicatedPool, isFalse);
    expect(engine.profile.policiesUsingPool('pool-shared'), isEmpty);
  });

  test('剥离为单一节点：直钉节点，保留专属克隆，切回池模式绑回克隆', () {
    final EngineController engine =
        engineFor(_profile(<FlowPolicy>[_rule('a'), _rule('b')]));
    final String sharedBefore = sharedJson(engine);

    expect(engine.detachPolicyFromSharedPool('b', singleNodeId: 'jp1'), isTrue);

    final FlowPolicy b = policyOf(engine, 'b');
    expect(b.hasDirectPin, isTrue);
    expect(b.directNodeId, 'jp1');
    expect(b.sharedExit, isFalse);
    // 不再引用共用池：保留引用是自己的专属克隆（成员/模式复制）。
    expect(b.poolId, isNot('pool-shared'));
    final ExitPool clone = engine.profile.poolById(b.poolId)!;
    expect(isDedicatedPoolForRule(clone, 'b'), isTrue);
    expect(clone.originPoolId, 'pool-shared');
    expect(clone.nodeIds, <String>['hk1', 'jp1']);
    expect(clone.selectorType, SelectorType.manual);
    expect(engine.profile.isRetainedPinPool(clone), isTrue);
    // 原池与他人不变。
    expect(sharedJson(engine), sharedBefore);
    expect(policyOf(engine, 'a').poolId, 'pool-shared');
    expect(policyOf(engine, 'a').sharedExit, isTrue);

    // 切回池模式绑回同一克隆，不新克隆、不回共用池。
    final int poolCount = engine.profile.pools.length;
    engine.updatePolicy('b', clearSelectedNodeId: true, sharedExit: false);
    final FlowPolicy back = policyOf(engine, 'b');
    expect(back.hasDirectPin, isFalse);
    expect(back.poolId, clone.id);
    expect(back.sharedExit, isFalse);
    expect(engine.profile.pools, hasLength(poolCount));
  });

  test('默认出口/兜底/链跳引用共用池不阻塞剥离且引用不变', () {
    final EngineController engine = engineFor(_profile(
      <FlowPolicy>[
        _rule('a'),
        _rule('b', fallbackPoolId: 'pool-shared'),
        _rule('c', chainHops: const <ChainHop>[ChainHop.pool('pool-shared')]),
      ],
      finalPoolId: 'pool-shared',
    ));
    final String sharedBefore = sharedJson(engine);

    expect(engine.detachPolicyFromSharedPool('a'), isTrue);

    expect(policyOf(engine, 'a').poolId, isNot('pool-shared'));
    expect(engine.profile.finalPoolId, 'pool-shared');
    expect(policyOf(engine, 'b').fallbackPoolId, 'pool-shared');
    expect(policyOf(engine, 'b').poolId, 'pool-shared');
    expect(policyOf(engine, 'c').hopPoolIds, <String>['pool-shared']);
    expect(sharedJson(engine), sharedBefore);
  });

  test('无引用旧专属原地复用（同 id、自定义名保留、定义被共用池覆盖）', () {
    final ExitPool oldDedicated = ExitPool(
      id: 'pool-a-old',
      name: '甲的旧出口',
      nodeIds: const <String>['us1'],
      selectorType: SelectorType.smart,
      originRuleId: 'a',
      generatedByRule: true,
      customName: true,
    );
    final EngineController engine = engineFor(_profile(
      <FlowPolicy>[_rule('a'), _rule('b')],
      pools: <ExitPool>[_proxy(), _shared(), oldDedicated],
    ));
    final int poolCountBefore = engine.profile.pools.length;

    expect(engine.detachPolicyFromSharedPool('a'), isTrue);

    expect(policyOf(engine, 'a').poolId, 'pool-a-old');
    final ExitPool clone = engine.profile.poolById('pool-a-old')!;
    expect(clone.name, '甲的旧出口');
    expect(clone.customName, isTrue);
    expect(clone.nodeIds, <String>['hk1', 'jp1']);
    expect(clone.selectorType, SelectorType.manual);
    expect(clone.originPoolId, 'pool-shared');
    expect(engine.profile.pools, hasLength(poolCountBefore));
  });

  test('被引用的旧专属不复用：新克隆，旧池原样保留', () {
    final ExitPool oldDedicated = ExitPool(
      id: 'pool-a-old',
      name: '甲的旧出口',
      nodeIds: const <String>['us1'],
      selectorType: SelectorType.smart,
      originRuleId: 'a',
      generatedByRule: true,
      customName: true,
    );
    final EngineController engine = engineFor(_profile(
      <FlowPolicy>[_rule('a'), _rule('b', fallbackPoolId: 'pool-a-old')],
      pools: <ExitPool>[_proxy(), _shared(), oldDedicated],
    ));

    expect(engine.detachPolicyFromSharedPool('a'), isTrue);

    expect(policyOf(engine, 'a').poolId, isNot('pool-a-old'));
    final ExitPool old = engine.profile.poolById('pool-a-old')!;
    expect(old.nodeIds, <String>['us1']);
    expect(old.selectorType, SelectorType.smart);
    expect(policyOf(engine, 'b').fallbackPoolId, 'pool-a-old');
  });

  test('关闭的共用规则也可剥离，关闭状态不变', () {
    final EngineController engine = engineFor(
        _profile(<FlowPolicy>[_rule('a', enabled: false), _rule('b')]));

    expect(engine.detachPolicyFromSharedPool('a'), isTrue);

    expect(policyOf(engine, 'a').enabled, isFalse);
    expect(policyOf(engine, 'a').sharedExit, isFalse);
    expect(
      isDedicatedPoolForRule(
          engine.profile.poolById(policyOf(engine, 'a').poolId)!, 'a'),
      isTrue,
    );
    expect(policyOf(engine, 'b').poolId, 'pool-shared');
  });

  test('链式共用池剥离：克隆复制链跳', () {
    final ExitPool chain = ExitPool(
      id: 'pool-shared',
      name: '共用链',
      nodeIds: const <String>['hk1', 'jp1'],
      chainNodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.auto,
    );
    final EngineController engine = engineFor(_profile(
      <FlowPolicy>[_rule('a'), _rule('b')],
      pools: <ExitPool>[_proxy(), chain],
    ));

    expect(engine.detachPolicyFromSharedPool('a'), isTrue);

    final ExitPool clone =
        engine.profile.poolById(policyOf(engine, 'a').poolId)!;
    expect(clone.chainNodeIds, <String>['hk1', 'jp1']);
    expect(engine.profile.poolById('pool-shared')!.chainNodeIds,
        <String>['hk1', 'jp1']);
    expect(policyOf(engine, 'b').poolId, 'pool-shared');
  });

  test('拒绝剥离不改 profile：不存在/已专属/已单节点/非 route/空节点', () {
    final ExitPool dedicated = ExitPool(
      id: 'pool-a',
      name: '甲出口',
      nodeIds: const <String>['hk1'],
      originRuleId: 'a',
      generatedByRule: true,
      customName: true,
    );
    final EngineController engine = engineFor(_profile(
      <FlowPolicy>[
        _rule('a', poolId: 'pool-a', sharedExit: false),
        _rule('b', pin: 'hk1', sharedExit: false),
        _rule('c', action: const FlowAction.direct(), sharedExit: false),
      ],
      pools: <ExitPool>[_proxy(), _shared(), dedicated],
    ));
    final String before = profileJson(engine);

    expect(engine.detachPolicyFromSharedPool('missing'), isFalse);
    expect(engine.detachPolicyFromSharedPool('a'), isFalse);
    expect(engine.detachPolicyFromSharedPool('b'), isFalse);
    expect(
        engine.detachPolicyFromSharedPool('b', singleNodeId: 'jp1'), isFalse);
    expect(engine.detachPolicyFromSharedPool('c'), isFalse);
    expect(profileJson(engine), before);

    final EngineController sharedEngine =
        engineFor(_profile(<FlowPolicy>[_rule('a'), _rule('b')]));
    final String sharedBefore = profileJson(sharedEngine);
    expect(sharedEngine.detachPolicyFromSharedPool('a', singleNodeId: '  '),
        isFalse);
    expect(profileJson(sharedEngine), sharedBefore);
  });

  test('整池改专属已禁用：理想情形也拒绝且不改 profile', () {
    final EngineController engine =
        engineFor(_profile(<FlowPolicy>[_rule('a'), _rule('b')]));
    final String before = profileJson(engine);

    expect(engine.convertPoolToDedicated('pool-shared', 'a'), isFalse);
    expect(engine.convertPoolToDedicated('pool-proxy', 'a'), isFalse);
    expect(engine.convertPoolToDedicated('pool-missing', 'a'), isFalse);

    expect(profileJson(engine), before);
    expect(engine.profile.poolById('pool-shared')!.isDedicatedPool, isFalse);
    for (final String id in <String>['a', 'b']) {
      expect(policyOf(engine, id).poolId, 'pool-shared');
      expect(policyOf(engine, id).sharedExit, isTrue);
    }
  });
}
