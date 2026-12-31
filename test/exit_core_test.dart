/// 出口核心：专属 / 共用 / 单一，规则关闭同步停用专属池。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';

ProxyNode _node(String id) => ProxyNode(
      id: id,
      name: id.toUpperCase(),
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true},
    );

final List<ProxyNode> _nodes = <ProxyNode>[_node('hk1'), _node('jp1')];

ExitPool _shared() => ExitPool(
      id: 'pool-proxy',
      name: 'Proxy',
      nodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.auto,
    );

ExitPool _dedicated({String id = 'pool-a', String ruleId = 'a'}) => ExitPool(
      id: id,
      name: '甲出口',
      nodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.auto,
      originRuleId: ruleId,
      generatedByRule: true,
    );

FlowPolicy _rule(
  String id, {
  String? poolId = 'pool-a',
  bool enabled = true,
  bool sharedExit = false,
  String? fallbackPoolId,
  List<ChainHop>? chainHops,
  String? pin,
}) =>
    FlowPolicy(
      id: id,
      name: id == 'a' ? '甲' : '乙',
      flowClass: FlowClass(
        id: 'class-$id',
        name: id,
        domainSuffixes: <String>['$id.example'],
      ),
      poolId: poolId,
      enabled: enabled,
      sharedExit: sharedExit,
      fallbackPoolId: fallbackPoolId,
      chainHops: chainHops,
      selectorType: pin == null ? SelectorType.auto : SelectorType.manual,
      selectedNodeId: pin,
    );

RoutingProfile _profile(List<FlowPolicy> policies,
        {List<ExitPool>? pools, String? finalPoolId = 'pool-proxy'}) =>
    RoutingProfile(
      id: 'p',
      name: 'p',
      pools: pools ?? <ExitPool>[_shared(), _dedicated()],
      policies: policies,
      finalPoolId: finalPoolId,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('关规则：专属池停用、不上首页、不编译不测速；重开恢复同一池', () {
    final RoutingProfile off =
        _profile(<FlowPolicy>[_rule('a', enabled: false)]);
    final ExitPool pool = off.poolById('pool-a')!;
    expect(off.isPoolInactive(pool), isTrue);
    expect(off.homePools.map((p) => p.id), isNot(contains('pool-a')));
    expect(urltestPoolIds(off, _nodes), isNot(contains('pool-a')));
    final Map<String, dynamic> config = compileConfig(off, _nodes);
    final List<String> tags = <String>[
      for (final Object? o in config['outbounds'] as List)
        (o as Map)['tag'] as String,
    ];
    expect(tags.where((t) => t.contains('甲出口')), isEmpty);

    final RoutingProfile on = _profile(<FlowPolicy>[_rule('a')]);
    expect(on.isPoolInactive(on.poolById('pool-a')!), isFalse);
    expect(on.homePools.map((p) => p.id), contains('pool-a'));
    expect(urltestPoolIds(on, _nodes), contains('pool-a'));
  });

  test('被引用保持：兜底 / 链跳 / 他规则 / 默认出口', () {
    final RoutingProfile fallback = _profile(<FlowPolicy>[
      _rule('a', enabled: false),
      _rule('b', poolId: 'pool-proxy', fallbackPoolId: 'pool-a'),
    ]);
    expect(fallback.isPoolInactive(fallback.poolById('pool-a')!), isFalse);

    final RoutingProfile hop = _profile(<FlowPolicy>[
      _rule('a', enabled: false),
      _rule('b',
          poolId: 'pool-proxy',
          chainHops: const <ChainHop>[ChainHop.pool('pool-a')]),
    ]);
    expect(hop.isPoolInactive(hop.poolById('pool-a')!), isFalse);

    final RoutingProfile other = _profile(<FlowPolicy>[
      _rule('a', enabled: false),
      _rule('b', poolId: 'pool-a'),
    ]);
    expect(other.isPoolInactive(other.poolById('pool-a')!), isFalse);

    final RoutingProfile fin = _profile(
      <FlowPolicy>[_rule('a', enabled: false)],
      finalPoolId: 'pool-a',
    );
    expect(fin.isPoolInactive(fin.poolById('pool-a')!), isFalse);
  });

  test('共用绑定不被迁移拆开，克隆整条仍共用同一池', () {
    final RoutingProfile profile = _profile(<FlowPolicy>[
      _rule('a', poolId: 'pool-proxy', sharedExit: true),
      _rule('b', poolId: 'pool-proxy', sharedExit: true),
    ], pools: <ExitPool>[
      _shared()
    ]);
    final RoutingProfile migrated = migrateProfileSimpleGroups(profile);
    expect(migrated.pools, hasLength(1));
    expect(migrated.policies.every((p) => p.poolId == 'pool-proxy'), isTrue);
    expect(migrated.policiesUsingPool('pool-proxy'), hasLength(2));

    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(profile);
    final FlowPolicy? copy = engine.duplicatePolicy('a');
    expect(copy!.poolId, 'pool-proxy');
    expect(copy.sharedExit, isTrue);
    expect(engine.profile.pools, hasLength(1));
  });

  test('专属改共用；整池改专属已禁用（默认出口更不能转）', () {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(_profile(<FlowPolicy>[_rule('a')]));
    expect(engine.convertPoolToShared('pool-a'), isTrue);
    expect(engine.profile.poolById('pool-a')!.isDedicatedPool, isFalse);
    expect(engine.profile.policies.single.sharedExit, isTrue);

    engine.updatePolicy('a', poolId: 'pool-proxy', sharedExit: true);
    // 乙也共用 Proxy，再把 Proxy 改成甲专属：乙克隆专属，出口不变。
    final FlowPolicy? copy = engine.duplicatePolicy('a');
    expect(copy, isNotNull);
    // Proxy 是默认出口，转换应拒绝（不能冒充纯专属）。
    expect(engine.convertPoolToDedicated('pool-proxy', 'a'), isFalse);
  });

  test('整池改专属已禁用：非默认池也拒绝，规则仍共用原池', () {
    final ExitPool shared = ExitPool(
      id: 'pool-shared',
      name: '共用池',
      nodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.smart,
    );
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(_profile(
      <FlowPolicy>[
        _rule('a', poolId: 'pool-shared', sharedExit: true),
        _rule('b', poolId: 'pool-shared', sharedExit: true),
      ],
      pools: <ExitPool>[_shared(), shared],
    ));
    // 整池改专属已禁用：改走逐条规则剥离
    // （detachPolicyFromSharedPool，见 shared_pool_detach_test）。
    expect(engine.convertPoolToDedicated('pool-shared', 'a'), isFalse);
    final FlowPolicy a = engine.profile.policies.firstWhere((p) => p.id == 'a');
    final FlowPolicy b = engine.profile.policies.firstWhere((p) => p.id == 'b');
    expect(a.poolId, 'pool-shared');
    expect(a.sharedExit, isTrue);
    expect(b.poolId, 'pool-shared');
    expect(b.sharedExit, isTrue);
    expect(engine.profile.poolById('pool-shared')!.isDedicatedPool, isFalse);
    expect(engine.profile.poolById('pool-shared')!.selectorType,
        SelectorType.smart);
  });

  test('专属重命名后规则改名不覆盖', () {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(_profile(<FlowPolicy>[_rule('a')]));
    expect(engine.renameDedicatedPool('pool-a', '我的出口'), isTrue);
    engine.updatePolicy('a', name: '甲改名');
    expect(engine.profile.poolById('pool-a')!.name, '我的出口');
    expect(engine.profile.poolById('pool-a')!.customName, isTrue);
  });

  test('单一节点：保留池不列为当前出口、不测速；改专属绑回同一池', () {
    final RoutingProfile profile =
        _profile(<FlowPolicy>[_rule('a', pin: 'hk1')]);
    final ExitPool pool = profile.poolById('pool-a')!;
    expect(profile.isRetainedPinPool(pool), isTrue);
    expect(profile.isPoolInactive(pool), isTrue);
    expect(urltestPoolIds(profile, _nodes), isNot(contains('pool-a')));

    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(profile);
    engine.updatePolicy('a',
        poolId: 'pool-a', clearSelectedNodeId: true, sharedExit: false);
    final FlowPolicy a = engine.profile.policies.single;
    expect(a.hasDirectPin, isFalse);
    expect(a.poolId, 'pool-a');
  });
}
