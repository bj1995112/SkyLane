/// 出口不变量修复：inactive 孤儿/direct/block/改绑旧专属与暂存引用、
/// 专属 sharedExit=false / 共用非专属、convert 不假成功、
/// updatePolicy 硬保证与单节点保留引用、重命名查暂存保留名、
/// 删除保留引用含暂存、停用专属池可删除并同步清绑定。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';

ExitPool _shared({String id = 'pool-proxy', String name = 'Proxy'}) => ExitPool(
      id: id,
      name: name,
      nodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.auto,
    );

ExitPool _dedicated({
  String id = 'pool-a',
  String name = '甲出口',
  String? ruleId = 'a',
  String? sourceTemplateId,
}) =>
    ExitPool(
      id: id,
      name: name,
      nodeIds: const <String>['hk1', 'jp1'],
      selectorType: SelectorType.auto,
      originRuleId: ruleId,
      generatedByRule: true,
      sourceTemplateId: sourceTemplateId,
      // Fixture names are explicit; keep load migration from
      // syncing them to the rule name.
      customName: true,
    );

FlowPolicy _rule(
  String id, {
  String? poolId = 'pool-a',
  bool enabled = true,
  bool sharedExit = false,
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
  bool finalDirect = false,
  Map<String, PolicyPoolBinding>? preservedPolicyBindings,
  String? preservedFinalPoolId,
  Map<String, ExitPool>? preservedBuiltinPools,
  Map<String, ExitPool>? preservedScenePools,
}) =>
    RoutingProfile(
      id: 'p',
      name: 'p',
      pools: pools ?? <ExitPool>[_shared(), _dedicated()],
      policies: policies,
      finalPoolId: finalPoolId,
      finalDirect: finalDirect,
      preservedPolicyBindings: preservedPolicyBindings,
      preservedFinalPoolId: preservedFinalPoolId,
      preservedBuiltinPools: preservedBuiltinPools,
      preservedScenePools: preservedScenePools,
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

  group('inactive：孤儿 / direct / block / 改绑旧专属 / 暂存引用', () {
    test('孤儿专属（owner 不存在或未盖 origin）停用', () {
      final RoutingProfile ghost = _profile(
        <FlowPolicy>[],
        pools: <ExitPool>[_shared(), _dedicated(ruleId: 'ghost')],
      );
      expect(ghost.isPoolInactive(ghost.poolById('pool-a')!), isTrue);

      final RoutingProfile unstamped = _profile(
        <FlowPolicy>[],
        pools: <ExitPool>[_shared(), _dedicated(ruleId: null)],
      );
      expect(unstamped.isPoolInactive(unstamped.poolById('pool-a')!), isTrue);
    });

    test('owner direct / block / 改绑他池，旧专属停用', () {
      for (final FlowAction action in <FlowAction>[
        const FlowAction.direct(),
        const FlowAction.block(),
      ]) {
        final RoutingProfile profile =
            _profile(<FlowPolicy>[_rule('a', action: action)]);
        expect(profile.isPoolInactive(profile.poolById('pool-a')!), isTrue,
            reason: action.type.name);
      }
      final RoutingProfile rebound =
          _profile(<FlowPolicy>[_rule('a', poolId: 'pool-proxy')]);
      expect(rebound.isPoolInactive(rebound.poolById('pool-a')!), isTrue);
      expect(rebound.homePools.map((p) => p.id), isNot(contains('pool-a')));
    });

    test('owner 启用 route 真绑定时不停用', () {
      final RoutingProfile profile = _profile(<FlowPolicy>[_rule('a')]);
      expect(profile.isPoolInactive(profile.poolById('pool-a')!), isFalse);
    });

    test('暂存引用保持：preservedPolicyBindings / preservedFinalPoolId', () {
      final RoutingProfile binding = _profile(
        <FlowPolicy>[_rule('a', enabled: false)],
        preservedPolicyBindings: <String, PolicyPoolBinding>{
          'x': PolicyPoolBinding(poolId: 'pool-a'),
        },
      );
      expect(binding.isPoolInactive(binding.poolById('pool-a')!), isFalse);
      expect(binding.preservedReferencedPoolIds, contains('pool-a'));
      expect(binding.allReferencedPoolIds, contains('pool-a'));

      final RoutingProfile fin = _profile(
        <FlowPolicy>[_rule('a', enabled: false)],
        finalDirect: true,
        preservedFinalPoolId: 'pool-a',
      );
      expect(fin.isPoolInactive(fin.poolById('pool-a')!), isFalse);
    });

    test('停用规则的兜底、他人 pin 保留引用不保持活跃', () {
      final RoutingProfile fallback = _profile(<FlowPolicy>[
        _rule('a', enabled: false),
        _rule('b',
            poolId: 'pool-proxy', enabled: false, fallbackPoolId: 'pool-a'),
      ]);
      expect(fallback.isPoolInactive(fallback.poolById('pool-a')!), isTrue);

      final RoutingProfile pin = _profile(<FlowPolicy>[
        _rule('a', enabled: false),
        _rule('b', pin: 'hk1'),
      ]);
      expect(pin.isPoolInactive(pin.poolById('pool-a')!), isTrue);
    });
  });

  group('出口转换不变量与 convert 不假成功', () {
    test('孤儿专属改共用真成功，ownership 与来源标记真清掉', () {
      final EngineController engine = engineFor(_profile(
        <FlowPolicy>[_rule('a')],
        pools: <ExitPool>[
          _shared(),
          _dedicated(ruleId: 'ghost', sourceTemplateId: 'preset-full'),
        ],
      ));
      expect(engine.profile.isPoolInactive(engine.profile.poolById('pool-a')!),
          isTrue);
      expect(engine.convertPoolToShared('pool-a'), isTrue);
      final ExitPool pool = engine.profile.poolById('pool-a')!;
      expect(pool.isDedicatedPool, isFalse);
      expect(pool.originRuleId, isNull);
      expect(pool.generatedByRule, isFalse);
      expect(pool.sourceTemplateId, isNull);
      // Load migration cloned rule a onto its own dedicated
      // pool; converting the orphan does not move it.
      expect(policyOf(engine, 'a').poolId, isNot('pool-a'));
      expect(policyOf(engine, 'a').sharedExit, isFalse);
    });

    test('改绑旧专属改共用真成功，不被标记恢复还原', () {
      final EngineController engine = engineFor(_profile(
        <FlowPolicy>[_rule('a', poolId: 'pool-proxy', sharedExit: true)],
      ));
      expect(engine.convertPoolToShared('pool-a'), isTrue);
      expect(engine.profile.poolById('pool-a')!.isDedicatedPool, isFalse);
      expect(policyOf(engine, 'a').poolId, 'pool-proxy');
    });

    test('单节点保留的专属改共用：pin 不变，sharedExit 保持 false', () {
      final EngineController engine =
          engineFor(_profile(<FlowPolicy>[_rule('a', pin: 'hk1')]));
      expect(engine.convertPoolToShared('pool-a'), isTrue);
      expect(engine.profile.poolById('pool-a')!.isDedicatedPool, isFalse);
      final FlowPolicy a = policyOf(engine, 'a');
      expect(a.hasDirectPin, isTrue);
      expect(a.poolId, 'pool-a');
      expect(a.sharedExit, isFalse);
    });

    test('不存在 / 已共用改共用返回 false 且不改 profile', () {
      final EngineController engine =
          engineFor(_profile(<FlowPolicy>[_rule('a')]));
      expect(engine.convertPoolToShared('pool-missing'), isFalse);
      expect(engine.convertPoolToShared('pool-proxy'), isFalse);
      expect(engine.profile.poolById('pool-a')!.isDedicatedPool, isTrue);
    });

    test('改专属拒绝暂存 / 保留 final / 兜底引用，不假成功不改动', () {
      final List<RoutingProfile> cases = <RoutingProfile>[
        _profile(
          <FlowPolicy>[_rule('a', poolId: 'pool-s', sharedExit: true)],
          pools: <ExitPool>[_shared(), _shared(id: 'pool-s', name: '共用池')],
          preservedPolicyBindings: <String, PolicyPoolBinding>{
            'x': PolicyPoolBinding(poolId: 'pool-s'),
          },
        ),
        _profile(
          <FlowPolicy>[_rule('a', poolId: 'pool-s', sharedExit: true)],
          pools: <ExitPool>[_shared(), _shared(id: 'pool-s', name: '共用池')],
          preservedFinalPoolId: 'pool-s',
        ),
        _profile(
          <FlowPolicy>[_rule('a', poolId: 'pool-s', sharedExit: true)],
          pools: <ExitPool>[_shared(), _shared(id: 'pool-s', name: '共用池')],
          finalPoolId: 'pool-s',
          finalDirect: true,
        ),
        _profile(
          <FlowPolicy>[
            _rule('a', poolId: 'pool-s', sharedExit: true),
            _rule('b', poolId: 'pool-proxy', fallbackPoolId: 'pool-s'),
          ],
          pools: <ExitPool>[_shared(), _shared(id: 'pool-s', name: '共用池')],
        ),
      ];
      for (final RoutingProfile profile in cases) {
        final EngineController engine = engineFor(profile);
        expect(engine.convertPoolToDedicated('pool-s', 'a'), isFalse);
        expect(engine.profile.poolById('pool-s')!.isDedicatedPool, isFalse);
        expect(policyOf(engine, 'a').poolId, 'pool-s');
        expect(policyOf(engine, 'a').sharedExit, isTrue);
      }
    });

    test('改专属 keeper 是 pin / direct 时拒绝', () {
      final EngineController pinEngine = engineFor(_profile(
        <FlowPolicy>[_rule('a', poolId: 'pool-s', pin: 'hk1')],
        pools: <ExitPool>[_shared(), _shared(id: 'pool-s', name: '共用池')],
      ));
      expect(pinEngine.convertPoolToDedicated('pool-s', 'a'), isFalse);

      final EngineController directEngine = engineFor(_profile(
        <FlowPolicy>[
          _rule('a', poolId: 'pool-s', action: const FlowAction.direct())
        ],
        pools: <ExitPool>[_shared(), _shared(id: 'pool-s', name: '共用池')],
      ));
      expect(directEngine.convertPoolToDedicated('pool-s', 'a'), isFalse);
    });

    test('整池改专属已禁用：他人 pin / direct 保留引用也不动', () {
      final EngineController engine = engineFor(_profile(
        <FlowPolicy>[
          _rule('a', poolId: 'pool-s', sharedExit: true),
          _rule('b', poolId: 'pool-s', pin: 'hk1'),
          _rule('c', poolId: 'pool-s', action: const FlowAction.direct()),
        ],
        pools: <ExitPool>[_shared(), _shared(id: 'pool-s', name: '共用池')],
      ));
      expect(engine.convertPoolToDedicated('pool-s', 'a'), isFalse);
      expect(policyOf(engine, 'a').poolId, 'pool-s');
      expect(policyOf(engine, 'a').sharedExit, isTrue);
      for (final String id in <String>['b', 'c']) {
        final FlowPolicy p = policyOf(engine, id);
        expect(p.poolId, 'pool-s');
        expect(p.sharedExit, isFalse);
      }
      expect(engine.profile.poolById('pool-s')!.isDedicatedPool, isFalse);
      expect(policyOf(engine, 'b').hasDirectPin, isTrue);
      expect(policyOf(engine, 'c').action.type, FlowActionType.direct);
    });

    test('整池改专属已禁用：旧专属不清理、绑定不改', () {
      final EngineController engine = engineFor(_profile(
        <FlowPolicy>[
          _rule('a', poolId: 'pool-s', sharedExit: true),
          _rule('b', poolId: 'pool-s', sharedExit: true),
        ],
        pools: <ExitPool>[
          _shared(),
          _shared(id: 'pool-s', name: '共用池'),
          _dedicated(id: 'pool-a-old', name: '甲旧出口'),
          _dedicated(id: 'pool-b-old', name: '乙旧出口', ruleId: 'b'),
        ],
        preservedPolicyBindings: <String, PolicyPoolBinding>{
          'x': PolicyPoolBinding(poolId: 'pool-b-old'),
        },
      ));
      expect(engine.convertPoolToDedicated('pool-s', 'a'), isFalse);
      expect(engine.profile.poolById('pool-a-old'), isNotNull);
      expect(engine.profile.poolById('pool-b-old'), isNotNull);
      expect(policyOf(engine, 'a').poolId, 'pool-s');
      expect(policyOf(engine, 'a').sharedExit, isTrue);
      expect(policyOf(engine, 'b').poolId, 'pool-s');
      expect(policyOf(engine, 'b').sharedExit, isTrue);
      expect(engine.profile.poolById('pool-s')!.isDedicatedPool, isFalse);
    });
  });

  group('updatePolicy sharedExit 硬保证 / 单节点保留引用', () {
    test('绑自己专属传 sharedExit=true 也清 false', () {
      final EngineController engine =
          engineFor(_profile(<FlowPolicy>[_rule('a')]));
      engine.updatePolicy('a', poolId: 'pool-a', sharedExit: true);
      expect(policyOf(engine, 'a').poolId, 'pool-a');
      expect(policyOf(engine, 'a').sharedExit, isFalse);
    });

    test('绑他人专属传 sharedExit=true 克隆自己专属且 false，他人池不动', () {
      final EngineController engine = engineFor(_profile(
        <FlowPolicy>[_rule('a'), _rule('b', poolId: 'pool-b')],
        pools: <ExitPool>[
          _shared(),
          _dedicated(),
          _dedicated(id: 'pool-b', name: '乙出口', ruleId: 'b'),
        ],
      ));
      engine.updatePolicy('a', poolId: 'pool-b', sharedExit: true);
      final FlowPolicy a = policyOf(engine, 'a');
      expect(a.poolId, isNot('pool-b'));
      expect(a.sharedExit, isFalse);
      expect(isDedicatedPoolForRule(engine.profile.poolById(a.poolId)!, 'a'),
          isTrue);
      expect(policyOf(engine, 'b').poolId, 'pool-b');
    });

    test('真共用非专属保持 true；旧专属被暂存引用时不删', () {
      final EngineController engine = engineFor(_profile(
        <FlowPolicy>[_rule('a')],
        preservedPolicyBindings: <String, PolicyPoolBinding>{
          'x': PolicyPoolBinding(poolId: 'pool-a'),
        },
      ));
      engine.updatePolicy('a', poolId: 'pool-proxy', sharedExit: true);
      expect(policyOf(engine, 'a').poolId, 'pool-proxy');
      expect(policyOf(engine, 'a').sharedExit, isTrue);
      expect(engine.profile.poolById('pool-a'), isNotNull);
    });

    test('单节点硬保留引用：clearPoolId 也不丢专属池', () {
      final EngineController engine =
          engineFor(_profile(<FlowPolicy>[_rule('a')]));
      engine.updatePolicy('a', selectedNodeId: 'hk1', clearPoolId: true);
      final FlowPolicy a = policyOf(engine, 'a');
      expect(a.hasDirectPin, isTrue);
      expect(a.poolId, 'pool-a');
      expect(a.sharedExit, isFalse);
    });

    test('单节点种子引用只填缺失且须真实存在', () {
      final EngineController seeded = engineFor(_profile(
        <FlowPolicy>[_rule('a', poolId: null)],
        pools: <ExitPool>[_shared()],
      ));
      seeded.updatePolicy('a', selectedNodeId: 'hk1', poolId: 'pool-proxy');
      expect(policyOf(seeded, 'a').poolId, 'pool-proxy');

      final EngineController dangling = engineFor(_profile(
        <FlowPolicy>[_rule('a', poolId: null)],
        pools: <ExitPool>[_shared()],
      ));
      dangling.updatePolicy('a', selectedNodeId: 'hk1', poolId: 'pool-nope');
      expect(policyOf(dangling, 'a').poolId, isNull);
    });

    test('clearPoolId / 改名 / 改 direct 动作都清掉非法 sharedExit', () {
      final EngineController cleared = engineFor(_profile(
        <FlowPolicy>[_rule('a', poolId: 'pool-proxy', sharedExit: true)],
        pools: <ExitPool>[_shared()],
      ));
      cleared.updatePolicy('a', clearPoolId: true);
      expect(policyOf(cleared, 'a').poolId, isNull);
      expect(policyOf(cleared, 'a').sharedExit, isFalse);

      final EngineController renamed = engineFor(_profile(
        <FlowPolicy>[_rule('a', sharedExit: true)],
      ));
      renamed.updatePolicy('a', name: '甲改名');
      expect(policyOf(renamed, 'a').sharedExit, isFalse);

      final EngineController direct = engineFor(_profile(
        <FlowPolicy>[_rule('a')],
      ));
      direct.updatePolicy('a',
          poolId: 'pool-proxy',
          sharedExit: true,
          action: const FlowAction.direct());
      expect(policyOf(direct, 'a').sharedExit, isFalse);
    });
  });

  group('renameDedicatedPool 查暂存保留名', () {
    test('与暂存场景池 / 暂存内置池同名拒绝且不改名', () {
      final EngineController scene = engineFor(_profile(
        <FlowPolicy>[_rule('a')],
        preservedScenePools: <String, ExitPool>{
          'pool-stash':
              _dedicated(id: 'pool-stash', name: '暂存出口', ruleId: 'ghost'),
        },
      ));
      expect(scene.renameDedicatedPool('pool-a', '暂存出口'), isFalse);
      expect(scene.profile.poolById('pool-a')!.name, '甲出口');

      final EngineController builtin = engineFor(_profile(
        <FlowPolicy>[_rule('a')],
        preservedBuiltinPools: <String, ExitPool>{
          'pool-ai': _shared(id: 'pool-ai', name: '自定义AI'),
        },
      ));
      expect(builtin.renameDedicatedPool('pool-a', '自定义AI'), isFalse);
      expect(builtin.profile.poolById('pool-a')!.name, '甲出口');
    });

    test('保留内置名拒绝；空闲名真成功并锁定 customName', () {
      final EngineController engine = engineFor(_profile(
        <FlowPolicy>[_rule('a')],
        pools: <ExitPool>[_dedicated()],
        finalPoolId: null,
      ));
      expect(engine.renameDedicatedPool('pool-a', 'Proxy'), isFalse);
      expect(engine.renameDedicatedPool('pool-a', '我的出口'), isTrue);
      expect(engine.profile.poolById('pool-a')!.name, '我的出口');
      expect(engine.profile.poolById('pool-a')!.customName, isTrue);
      expect(engine.renameDedicatedPool('pool-missing', 'x'), isFalse);
    });
  });

  group('删除保留引用含暂存', () {
    test('暂存绑定 / 暂存 final / finalDirect 保留 final 引用拒绝删除', () {
      final List<RoutingProfile> cases = <RoutingProfile>[
        _profile(
          <FlowPolicy>[],
          pools: <ExitPool>[_shared(), _shared(id: 'pool-s', name: '共用池')],
          preservedPolicyBindings: <String, PolicyPoolBinding>{
            'x': PolicyPoolBinding(poolId: 'pool-s'),
          },
        ),
        _profile(
          <FlowPolicy>[],
          pools: <ExitPool>[_shared(), _shared(id: 'pool-s', name: '共用池')],
          preservedFinalPoolId: 'pool-s',
        ),
        _profile(
          <FlowPolicy>[],
          pools: <ExitPool>[_shared(id: 'pool-s', name: '共用池')],
          finalPoolId: 'pool-s',
          finalDirect: true,
        ),
      ];
      for (final RoutingProfile profile in cases) {
        final EngineController engine = engineFor(profile);
        expect(engine.deletePool('pool-s'), isFalse);
        expect(engine.profile.poolById('pool-s'), isNotNull);
      }
    });

    test('不存在返回 false；无引用暂存池可删', () {
      final EngineController engine = engineFor(_profile(
        <FlowPolicy>[],
        preservedScenePools: <String, ExitPool>{
          'pool-stash':
              _dedicated(id: 'pool-stash', name: '暂存出口', ruleId: 'ghost'),
        },
      ));
      expect(engine.deletePool('pool-missing'), isFalse);
      expect(engine.deletePool('pool-stash'), isTrue);
      expect(engine.profile.preservedScenePools, isEmpty);
    });

    test('删无关池不误伤指向场景暂存池的暂存绑定', () {
      final EngineController engine = engineFor(_profile(
        <FlowPolicy>[],
        pools: <ExitPool>[_shared(), _shared(id: 'pool-x', name: '闲置池')],
        preservedScenePools: <String, ExitPool>{
          'pool-stash':
              _dedicated(id: 'pool-stash', name: '暂存出口', ruleId: 'ghost'),
        },
        preservedPolicyBindings: <String, PolicyPoolBinding>{
          'x': PolicyPoolBinding(poolId: 'pool-stash'),
        },
      ));
      expect(engine.deletePool('pool-x'), isTrue);
      expect(engine.profile.preservedPolicyBindings['x']!.poolId, 'pool-stash');
      expect(engine.profile.preservedScenePools, contains('pool-stash'));
    });
  });

  group('停用专属池可删除，删除同步规则绑定', () {
    test('关规则池不消失只停用；删停用池同步清绑定；重开建新专属', () {
      final EngineController engine =
          engineFor(_profile(<FlowPolicy>[_rule('a')]));
      engine.setPolicyEnabled('a', false);
      // 关闭不删池：池还在、停用、不上首页、绑定不变。
      expect(engine.profile.poolById('pool-a'), isNotNull);
      expect(engine.profile.isPoolInactive(engine.profile.poolById('pool-a')!),
          isTrue);
      expect(
          engine.profile.homePools.map((p) => p.id), isNot(contains('pool-a')));
      expect(policyOf(engine, 'a').poolId, 'pool-a');

      expect(engine.deletePool('pool-a'), isTrue);
      expect(engine.profile.poolById('pool-a'), isNull);
      final FlowPolicy deleted = policyOf(engine, 'a');
      expect(deleted.poolId, isNull);
      expect(deleted.sharedExit, isFalse);
      expect(deleted.enabled, isFalse);

      engine.setPolicyEnabled('a', true);
      final FlowPolicy reopened = policyOf(engine, 'a');
      expect(reopened.enabled, isTrue);
      expect(reopened.poolId, isNotNull);
      expect(reopened.poolId, isNot('pool-a'));
      expect(reopened.sharedExit, isFalse);
      expect(
        isDedicatedPoolForRule(engine.profile.poolById(reopened.poolId)!, 'a'),
        isTrue,
      );
    });

    test('删 pin 保留的停用专属：pin 不变，绑定清掉，切回池模式建新专属', () {
      final EngineController engine =
          engineFor(_profile(<FlowPolicy>[_rule('a', pin: 'hk1')]));
      expect(engine.deletePool('pool-a'), isTrue);
      final FlowPolicy a = policyOf(engine, 'a');
      expect(a.hasDirectPin, isTrue);
      expect(a.directNodeId, 'hk1');
      expect(a.poolId, isNull);

      engine.updatePolicy('a', clearSelectedNodeId: true, sharedExit: false);
      final FlowPolicy back = policyOf(engine, 'a');
      expect(back.hasDirectPin, isFalse);
      expect(back.poolId, isNotNull);
      expect(back.poolId, isNot('pool-a'));
      expect(isDedicatedPoolForRule(engine.profile.poolById(back.poolId)!, 'a'),
          isTrue);
    });

    test('删 direct / block 规则的停用专属同步清绑定，动作不变', () {
      for (final FlowAction action in <FlowAction>[
        const FlowAction.direct(),
        const FlowAction.block(),
      ]) {
        final EngineController engine =
            engineFor(_profile(<FlowPolicy>[_rule('a', action: action)]));
        expect(engine.deletePool('pool-a'), isTrue, reason: action.type.name);
        expect(policyOf(engine, 'a').poolId, isNull);
        expect(policyOf(engine, 'a').action.type, action.type);
      }
    });

    test('活跃专属 / 共用绑定池不可删；停用池有兜底或暂存引用也不可删', () {
      final EngineController active =
          engineFor(_profile(<FlowPolicy>[_rule('a')]));
      expect(active.deletePool('pool-a'), isFalse);
      expect(policyOf(active, 'a').poolId, 'pool-a');

      final EngineController shared = engineFor(_profile(
        <FlowPolicy>[_rule('a', poolId: 'pool-s', sharedExit: true)],
        pools: <ExitPool>[_shared(), _shared(id: 'pool-s', name: '共用池')],
      ));
      expect(shared.deletePool('pool-s'), isFalse);

      final EngineController fallback = engineFor(_profile(<FlowPolicy>[
        _rule('a', enabled: false),
        _rule('b',
            poolId: 'pool-proxy', enabled: false, fallbackPoolId: 'pool-a'),
      ]));
      expect(fallback.deletePool('pool-a'), isFalse);
      expect(policyOf(fallback, 'a').poolId, 'pool-a');

      final EngineController preserved = engineFor(_profile(
        <FlowPolicy>[_rule('a', enabled: false)],
        preservedPolicyBindings: <String, PolicyPoolBinding>{
          'x': PolicyPoolBinding(poolId: 'pool-a'),
        },
      ));
      expect(preserved.deletePool('pool-a'), isFalse);
      expect(policyOf(preserved, 'a').poolId, 'pool-a');
    });
  });

  group('迁移与复制守不变量', () {
    test('迁移：专属 sharedExit 清 false，共用非专属保持 true', () {
      final RoutingProfile own = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[_rule('a', sharedExit: true)],
      ));
      expect(own.policies.single.poolId, 'pool-a');
      expect(own.policies.single.sharedExit, isFalse);

      final RoutingProfile other = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[_rule('a', poolId: 'pool-b', sharedExit: true)],
        pools: <ExitPool>[
          _shared(),
          _dedicated(id: 'pool-b', name: '乙出口', ruleId: 'b'),
        ],
      ));
      expect(other.policies.single.poolId, isNot('pool-b'));
      expect(other.policies.single.sharedExit, isFalse);
      expect(
        isDedicatedPoolForRule(
            other.poolById(other.policies.single.poolId)!, 'a'),
        isTrue,
      );

      final RoutingProfile shared = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[_rule('a', poolId: 'pool-proxy', sharedExit: true)],
        pools: <ExitPool>[_shared()],
      ));
      expect(shared.policies.single.sharedExit, isTrue);
    });

    test('迁移：pin / direct 的 sharedExit 清 false，保留引用不变', () {
      final RoutingProfile pin = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[_rule('a', pin: 'hk1', sharedExit: true)],
      ));
      expect(pin.policies.single.hasDirectPin, isTrue);
      expect(pin.policies.single.poolId, 'pool-a');
      expect(pin.policies.single.sharedExit, isFalse);

      final RoutingProfile direct = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[
          _rule('a',
              poolId: 'pool-proxy',
              sharedExit: true,
              action: const FlowAction.direct())
        ],
        pools: <ExitPool>[_shared()],
      ));
      expect(direct.policies.single.sharedExit, isFalse);
    });

    test('复制 sharedExit=true 的专属规则克隆专属，不共用源池', () {
      final EngineController engine = engineFor(_profile(
        <FlowPolicy>[_rule('a', sharedExit: true)],
      ));
      final FlowPolicy? copy = engine.duplicatePolicy('a');
      expect(copy, isNotNull);
      expect(copy!.poolId, isNot('pool-a'));
      expect(copy.sharedExit, isFalse);
      expect(
          isDedicatedPoolForRule(
              engine.profile.poolById(copy.poolId)!, copy.id),
          isTrue);
    });
  });
}
