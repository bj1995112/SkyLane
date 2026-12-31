/// 策略模型定版 v2（专属池）：每条绑池规则拥有专属池——第一次
/// 选模板池时克隆（成员口径/模式/pin/每池测速网址全复制，
/// sourceSubscriptionId 不复制），之后编辑只原地改专属池状态、
/// 永不新增；选单节点 = 直达 pin（manual + selectedNodeId），
/// 不建池，poolId 保留指向专属池，切回重绑同一池不新建。
/// 规则上没有模式、没有 follow 标记、没有 remembered-pool
/// 字段——poolId + 直达 pin 就是全部状态。原模板池永不被规则改动，改模板池
/// 不影响已克隆的专属池。存量迁移每条绑池规则克隆一份改绑
/// （命名=规则名），兜底/final 与预置/手动模板池保留，
/// 迁移幂等，多规则共用同一专属池的异常存量拆开克隆。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true},
    );

final List<ProxyNode> _nodes = <ProxyNode>[
  _node('hk1', 'HK 01'),
  _node('jp1', 'JP 01'),
  _node('us1', 'US 01'),
];

FlowPolicy _rule(
  String id, {
  String name = '',
  String? poolId = 'pool-proxy',
  SelectorType mode = SelectorType.auto,
  String? pin,
  List<ChainHop>? chainHops,
  FlowAction action = const FlowAction.route(),
  String? fallbackPoolId,
}) =>
    FlowPolicy(
      id: id,
      name: name.isEmpty ? id : name,
      flowClass: FlowClass(
        id: 'class-$id',
        name: name.isEmpty ? id : name,
        domainSuffixes: <String>['$id.example'],
      ),
      action: action,
      poolId: poolId,
      selectorType: mode,
      selectedNodeId: pin,
      chainHops: chainHops,
      fallbackPoolId: fallbackPoolId,
    );

ExitPool _pool({
  String id = 'pool-proxy',
  String name = 'Proxy',
  SelectorType mode = SelectorType.manual,
  String? pin = 'hk1',
  List<String> memberIds = const <String>['hk1', 'jp1', 'us1'],
  bool includeDirect = false,
  bool includeReject = false,
}) =>
    ExitPool(
      id: id,
      name: name,
      nodeIds: memberIds,
      selectorType: mode,
      selectedNodeId: pin,
      includeDirect: includeDirect,
      includeReject: includeReject,
    );

RoutingProfile _profile(
  List<FlowPolicy> policies, {
  List<ExitPool>? pools,
  String? finalPoolId = 'pool-proxy',
}) =>
    RoutingProfile(
      id: 'p',
      name: 'p',
      pools: pools ?? <ExitPool>[_pool()],
      policies: policies,
      finalPoolId: finalPoolId,
    );

ExitPool _dedicated(RoutingProfile profile, String ruleId) =>
    profile.pools.singleWhere((p) => isDedicatedPoolForRule(p, ruleId));

List<Map<String, dynamic>> _outbounds(Map<String, dynamic> config) =>
    (config['outbounds'] as List).cast<Map<String, dynamic>>();

Map<String, dynamic> _byTag(Map<String, dynamic> config, String tag) =>
    _outbounds(config).firstWhere((o) => o['tag'] == tag);

Map<String, dynamic> _routeRule(Map<String, dynamic> config, String ruleId) {
  final List<Map<String, dynamic>> rules =
      ((config['route'] as Map)['rules'] as List).cast<Map<String, dynamic>>();
  return rules.firstWhere(
    (r) =>
        r['domain_suffix'] is List &&
        (r['domain_suffix'] as List).contains('$ruleId.example'),
  );
}

String? _routeOutbound(Map<String, dynamic> config, String ruleId) =>
    _routeRule(config, ruleId)['outbound'] as String?;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('存量迁移：每条绑池规则克隆专属池', () {
    test('同批节点三条规则自动/智能/手动：三克隆三组，兜底不变', () {
      final RoutingProfile migrated = migrateProfileSimpleGroups(
        _profile(<FlowPolicy>[
          _rule('auto-rule', name: '自动规则', mode: SelectorType.auto),
          _rule('smart-rule', name: '智能规则', mode: SelectorType.smart),
          // 手动无 pin：基线经池组走模板 pin，克隆保留该 pin。
          _rule('manual-rule', name: '手动规则', mode: SelectorType.manual),
        ]),
      );

      expect(migrated.pools, hasLength(4), reason: '模板池 + 三个专属池');
      final List<ExitPool> clones =
          migrated.pools.where((p) => p.generatedByRule).toList();
      expect(clones, hasLength(3));
      expect(
        clones.map((p) => p.name),
        containsAll(<String>[
          '自动规则',
          '智能规则',
          '手动规则',
        ]),
      );
      for (final ExitPool clone in clones) {
        expect(clone.originPoolId, 'pool-proxy');
        expect(clone.originRuleId, isNotNull);
        expect(clone.nodeIds, <String>['hk1', 'jp1', 'us1']);
      }
      // 克隆保留 pin（切回手动可恢复）；手动无 pin 继承池 pin。
      expect(_dedicated(migrated, 'auto-rule').selectedNodeId, 'hk1');
      expect(_dedicated(migrated, 'manual-rule').selectedNodeId, 'hk1');
      for (final FlowPolicy policy in migrated.policies) {
        // 池绑规则归一为惰性 auto 形状：模式只在专属池上。
        expect(policy.selectorType, SelectorType.auto, reason: policy.id);
        expect(policy.selectedNodeId, isNull);
        expect(policy.poolId, _dedicated(migrated, policy.id).id);
      }
      // JSON 不再写 followPoolMode / lastPoolId 键。
      final String json = jsonEncode(migrated.toJson());
      expect(json.contains('followPoolMode'), isFalse);
      expect(json.contains('lastPoolId'), isFalse);
      // 原池永不被规则改动。
      final ExitPool template = migrated.poolById('pool-proxy')!;
      expect(template.selectorType, SelectorType.manual);
      expect(template.selectedNodeId, 'hk1');
      expect(template.generatedByRule, isFalse);

      final Map<String, dynamic> config = compileConfig(migrated, _nodes);
      expect(_routeOutbound(config, 'auto-rule'), '自动规则');
      expect(_routeOutbound(config, 'smart-rule'), '智能规则');
      expect(_routeOutbound(config, 'manual-rule'), '手动规则');
      expect((config['route'] as Map)['final'], 'Proxy');
      expect(_byTag(config, 'Proxy')['type'], 'selector');
      expect(_byTag(config, 'Proxy')['default'], 'HK 01');
      for (final String tag in <String>[
        '自动规则',
        '智能规则',
        '手动规则',
      ]) {
        expect(_byTag(config, tag)['outbounds'],
            <String>['HK 01', 'JP 01', 'US 01'],
            reason: tag);
      }
      expect(_byTag(config, '自动规则')['type'], 'urltest');
      expect(_byTag(config, '自动规则')['interval'], '15m');
      expect(_byTag(config, '智能规则')['type'], 'urltest');
      expect(_byTag(config, '智能规则')['interval'], '7m30s');
      expect(_byTag(config, '手动规则')['type'], 'selector');
      expect(_byTag(config, '手动规则')['default'], 'HK 01');
      // 一池一 selector tag，全局唯一。
      final List<String> tags =
          _outbounds(config).map((o) => o['tag'] as String).toList();
      expect(tags.toSet(), hasLength(tags.length));
    });

    test('两规则同模板同模式也各克隆一份，互不影响，原池不变', () {
      final RoutingProfile migrated = migrateProfileSimpleGroups(
        _profile(<FlowPolicy>[
          _rule('a', name: '甲', mode: SelectorType.manual, pin: 'hk1'),
          _rule('b', name: '乙', mode: SelectorType.manual, pin: 'hk1'),
        ]),
      );
      expect(migrated.pools, hasLength(3), reason: '不去重、不共享');
      final ExitPool aPool = _dedicated(migrated, 'a');
      final ExitPool bPool = _dedicated(migrated, 'b');
      expect(aPool.id, isNot(bPool.id));
      expect(aPool.name, '甲');
      expect(bPool.name, '乙');
      expect(aPool.selectorType, SelectorType.manual);
      expect(aPool.selectedNodeId, 'hk1');

      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(migrated);
      // 改甲的专属池模式：乙与模板池都不动。
      engine.setPoolSelector(aPool.id, selectorType: SelectorType.smart);
      expect(
          engine.profile.poolById(aPool.id)!.selectorType, SelectorType.smart);
      expect(engine.profile.poolById(aPool.id)!.selectedNodeId, 'hk1',
          reason: '切模式保留 pin');
      expect(
          engine.profile.poolById(bPool.id)!.selectorType, SelectorType.manual);
      // 改模板池：已克隆的专属池不跟随。
      engine.setPoolSelector('pool-proxy', selectorType: SelectorType.auto);
      expect(
          engine.profile.poolById(bPool.id)!.selectorType, SelectorType.manual);
      expect(engine.profile.poolById(bPool.id)!.selectedNodeId, 'hk1');
      // 切回手动恢复 pin。
      engine.setPoolSelector(aPool.id, selectorType: SelectorType.manual);
      expect(engine.profile.poolById(aPool.id)!.selectedNodeId, 'hk1');
    });

    test('成员口径完整复制，重名加后缀，不复制订阅归属', () {
      final ExitPool source = ExitPool(
        id: 'pool-proxy',
        name: 'Proxy',
        nodeIds: const <String>['hk1'],
        regionFilter: const <String>['HK', 'JP'],
        excludedNodeIds: const <String>['us1'],
        sourceSubscriptionIds: const <String>['sub-1'],
        protocolFilter: const <String>['vless'],
        nameKeywords: const <String>['高速'],
        nameExcludeKeywords: const <String>['倍率'],
        excludeMultiplierAbove: 2.0,
        includeAll: true,
        includeDirect: true,
        includeReject: true,
        selectorType: SelectorType.manual,
        selectedNodeId: 'hk1',
        sourceSubscriptionId: 'sub-1',
        urltestUrl: 'https://example.com/generate_204',
      );
      final RoutingProfile migrated = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[
          _rule('smart-a', name: '智能甲', mode: SelectorType.smart),
          _rule('smart-b', name: '智能乙', mode: SelectorType.smart),
        ],
        pools: <ExitPool>[
          source,
          _pool(
              id: 'pool-taken',
              name: '智能甲',
              mode: SelectorType.auto,
              pin: null),
        ],
      ));
      final ExitPool a = _dedicated(migrated, 'smart-a');
      final ExitPool b = _dedicated(migrated, 'smart-b');
      expect(a.name, '智能甲 2', reason: '重名加后缀');
      expect(b.name, '智能乙');
      for (final ExitPool clone in <ExitPool>[a, b]) {
        expect(clone.selectorType, SelectorType.smart);
        expect(exitPoolMemberDefinitionEquals(clone, source), isTrue);
        expect(clone.includeAll, isTrue);
        expect(clone.regionFilter, <String>['HK', 'JP']);
        expect(clone.urltestUrl, 'https://example.com/generate_204');
        expect(clone.sourceSubscriptionId, isNull, reason: '克隆不归订阅所有，更新不能覆盖');
      }
    });

    test('手动同 pin 也克隆；手动异 pin 直达不建池', () {
      final RoutingProfile migrated = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[
          _rule('same-mode',
              name: '同 pin', mode: SelectorType.manual, pin: 'hk1'),
          _rule('direct', mode: SelectorType.manual, pin: 'jp1'),
        ],
      ));
      expect(migrated.pools, hasLength(2), reason: '模板 + 同 pin 规则专属池');
      final FlowPolicy same =
          migrated.policies.firstWhere((p) => p.id == 'same-mode');
      expect(same.hasDirectPin, isFalse);
      expect(same.poolId, _dedicated(migrated, 'same-mode').id);
      expect(_dedicated(migrated, 'same-mode').selectedNodeId, 'hk1');
      final FlowPolicy direct =
          migrated.policies.firstWhere((p) => p.id == 'direct');
      expect(direct.directNodeId, 'jp1');
      expect(direct.poolId, 'pool-proxy', reason: 'poolId 保留指向所选模板，切池模式时克隆一次');
    });

    test('direct/reject/dns action 不克隆', () {
      final RoutingProfile migrated = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[
          _rule('d', action: const FlowAction.direct()),
          _rule('r', action: const FlowAction.reject()),
          _rule('n', action: const FlowAction.dns()),
          _rule('route', name: '路由', mode: SelectorType.manual, pin: 'hk1'),
        ],
      ));
      expect(migrated.pools, hasLength(2));
      expect(_dedicated(migrated, 'route').originPoolId, 'pool-proxy');
    });

    test('链式规则克隆出口池；链池整池克隆；链上手动 pin 折入克隆', () {
      final RoutingProfile chained = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[
          _rule('chained',
              name: '链规则',
              mode: SelectorType.manual,
              pin: 'jp1',
              chainHops: const <ChainHop>[ChainHop.none()]),
        ],
        pools: <ExitPool>[_pool(mode: SelectorType.auto, pin: null)],
      ));
      final ExitPool clone = _dedicated(chained, 'chained');
      expect(clone.selectorType, SelectorType.manual);
      expect(clone.selectedNodeId, 'jp1');
      expect(chained.policies.single.poolId, clone.id);
      expect(chained.policies.single.chainEnabled, isTrue);

      final ExitPool chainPool = ExitPool(
        id: 'pool-chain',
        name: '代理链',
        nodeIds: const <String>['hk1', 'us1'],
        chainNodeIds: const <String>['hk1', 'us1'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'us1',
      );
      final RoutingProfile chainBound = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[
          _rule('c1',
              name: '链一',
              poolId: 'pool-chain',
              mode: SelectorType.manual,
              pin: 'hk1'),
          _rule('c2',
              name: '链二',
              poolId: 'pool-chain',
              mode: SelectorType.manual,
              pin: 'hk1'),
        ],
        pools: <ExitPool>[_pool(), chainPool],
      ));
      expect(chainBound.pools, hasLength(4));
      expect(_dedicated(chainBound, 'c1').chainNodeIds, <String>['hk1', 'us1']);
      expect(_dedicated(chainBound, 'c2').chainNodeIds, <String>['hk1', 'us1']);
      expect(chainBound.poolById('pool-chain')!.generatedByRule, isFalse);
    });

    test('迁移幂等：重跑/JSON 往返不累积，新规则只克隆自己', () {
      final RoutingProfile migrated = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[_rule('smart', name: '智能', mode: SelectorType.smart)],
      ));
      expect(identical(migrateProfileSimpleGroups(migrated), migrated), isTrue);
      final RoutingProfile roundTrip = RoutingProfile.fromJson(
          jsonDecode(jsonEncode(migrated.toJson())) as Map<String, dynamic>);
      expect(roundTrip.pools.length, migrated.pools.length);
      expect(roundTrip.policies.single.poolId, migrated.policies.single.poolId);

      final RoutingProfile again = migrateProfileSimpleGroups(
        migrated.copyWith(policies: <FlowPolicy>[
          ...migrated.policies,
          _rule('smart-2', name: '智能二', mode: SelectorType.smart),
        ]),
      );
      expect(again.pools.length, migrated.pools.length + 1);
      expect(again.policies.first.poolId, migrated.policies.single.poolId);
      expect(_dedicated(again, 'smart-2').originPoolId, 'pool-proxy');
    });

    test('多规则共用同一专属池的异常存量拆开克隆', () {
      final ExitPool shared = ExitPool(
        id: 'pool-rule-a',
        name: '甲·自动最优',
        nodeIds: const <String>['hk1', 'jp1'],
        selectorType: SelectorType.auto,
        originRuleId: 'a',
        originPoolId: 'pool-proxy',
        generatedByRule: true,
      );
      final RoutingProfile migrated = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[
          _rule('a', name: '甲', poolId: 'pool-rule-a'),
          _rule('b', name: '乙', poolId: 'pool-rule-a'),
        ],
        pools: <ExitPool>[_pool(), shared],
      ));
      expect(migrated.policies.first.poolId, 'pool-rule-a');
      final ExitPool bPool = _dedicated(migrated, 'b');
      expect(bPool.id, isNot('pool-rule-a'));
      expect(bPool.nodeIds, <String>['hk1', 'jp1']);
      expect(migrated.policies.last.poolId, bPool.id);
    });

    test('已有专属池又绑模板：原地覆盖定义，不新增不留孤儿', () {
      final ExitPool dedicated = ExitPool(
        id: 'pool-rule-a',
        name: '甲·自动最优',
        nodeIds: const <String>['hk1'],
        selectorType: SelectorType.auto,
        originRuleId: 'a',
        originPoolId: 'pool-old',
        generatedByRule: true,
      );
      final RoutingProfile migrated = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[
          _rule('a', name: '甲', mode: SelectorType.manual, pin: 'hk1'),
        ],
        pools: <ExitPool>[_pool(), dedicated],
      ));
      expect(migrated.pools, hasLength(2), reason: '不新增池');
      final ExitPool reused = migrated.poolById('pool-rule-a')!;
      expect(reused.name, '甲', reason: 'id 不变，名字收敛为规则名');
      expect(reused.nodeIds, <String>['hk1', 'jp1', 'us1'],
          reason: '定义覆盖为所选模板');
      expect(reused.selectorType, SelectorType.manual);
      expect(reused.originPoolId, 'pool-proxy');
      expect(migrated.policies.single.poolId, 'pool-rule-a');
    });

    test('无 selectorType 极旧 JSON 按池模式克隆专属池', () {
      final Map<String, dynamic> json = _profile(<FlowPolicy>[
        _rule('old', name: '旧规则', mode: SelectorType.smart),
      ]).toJson();
      ((json['policies'] as List).single as Map).remove('selectorType');
      final RoutingProfile loaded = RoutingProfile.fromJson(
          jsonDecode(jsonEncode(json)) as Map<String, dynamic>);
      expect(loaded.policies.single.hasDirectPin, isFalse);
      final ExitPool clone = _dedicated(loaded, 'old');
      expect(clone.selectorType, SelectorType.manual,
          reason: '极旧数据骑池走，克隆复制池模式');
      expect(clone.selectedNodeId, 'hk1');
      expect(clone.name, '旧规则');
    });
  });

  group('直达 pin 编译', () {
    test('直达节点/直连/拦截不建组；REJECT 池下直达仍生效', () {
      final RoutingProfile profile = _profile(
        <FlowPolicy>[
          _rule('node', mode: SelectorType.manual, pin: 'jp1'),
          _rule('direct', mode: SelectorType.manual, pin: kDirectMemberId),
          _rule('reject', mode: SelectorType.manual, pin: kRejectMemberId),
          _rule('follow'),
        ],
        pools: <ExitPool>[
          _pool(pin: kRejectMemberId, includeReject: true),
        ],
      );
      final Map<String, dynamic> config = compileConfig(profile, _nodes);
      expect(_routeOutbound(config, 'node'), 'JP 01');
      expect(_routeOutbound(config, 'direct'), 'direct');
      expect(_routeRule(config, 'reject')['action'], 'reject');
      expect(_routeRule(config, 'follow')['action'], 'reject',
          reason: '跟随 REJECT 池的规则拒绝');
      expect(
          policyOutboundTagLabel(profile, profile.policies.first,
              nodes: _nodes),
          'JP 01');
    });

    test('直达节点消失回退绑定池组，validate 明说', () {
      final RoutingProfile profile = _profile(
        <FlowPolicy>[
          _rule('node', mode: SelectorType.manual, pin: 'gone'),
        ],
        pools: <ExitPool>[_pool(mode: SelectorType.smart, pin: null)],
      );
      final CompileResult result = compileConfigWithWarnings(profile, _nodes);
      expect(_routeOutbound(result.config, 'node'), 'Proxy');
      final List<CompileIssue> issues = validateCompileInputs(profile, _nodes);
      final CompileIssue issue =
          issues.firstWhere((i) => i.code == 'policy_pin_missing');
      expect(issue.message, contains('回退到出口池'));
      expect(
          result.warnings.map((w) => w.code), contains('policy_pin_missing'));
    });

    test('直达节点不在池成员内也编译（独立指定）', () {
      final RoutingProfile profile = _profile(
        <FlowPolicy>[
          _rule('node', mode: SelectorType.manual, pin: 'us1'),
        ],
        pools: <ExitPool>[
          _pool(memberIds: const <String>['hk1'], pin: 'hk1'),
        ],
      );
      final Map<String, dynamic> config = compileConfig(profile, _nodes);
      expect(_routeOutbound(config, 'node'), 'US 01');
    });
  });

  group('空池与 pin 消失', () {
    test('空池不生成 outbound，规则走兜底', () {
      final RoutingProfile profile = _profile(
        <FlowPolicy>[_rule('a', poolId: 'pool-empty')],
        pools: <ExitPool>[
          _pool(
              id: 'pool-empty',
              name: 'Empty',
              memberIds: const <String>[],
              mode: SelectorType.auto,
              pin: null),
          _pool(),
        ],
      );
      final CompileResult result = compileConfigWithWarnings(profile, _nodes);
      expect(
          _outbounds(result.config).where((o) => o['tag'] == 'Empty'), isEmpty);
      expect(_routeOutbound(result.config, 'a'), 'Proxy');
      expect(result.warnings.map((w) => w.code), contains('empty_exit_pool'));
    });

    test('空 final 池尾部 reject，不直连不指向不存在 tag', () {
      final RoutingProfile profile = _profile(
        const <FlowPolicy>[],
        pools: <ExitPool>[
          _pool(
              memberIds: const <String>[], mode: SelectorType.auto, pin: null),
        ],
      );
      final Map<String, dynamic> config = compileConfig(profile, _nodes);
      expect(_outbounds(config).where((o) => o['tag'] == 'Proxy'), isEmpty);
      final List<Map<String, dynamic>> rules =
          ((config['route'] as Map)['rules'] as List)
              .cast<Map<String, dynamic>>();
      expect(rules.last['action'], 'reject');
      expect(rules.last.containsKey('outbound'), isFalse);
    });

    test('池手动 pin 消失回退首成员，validate 警告', () {
      final RoutingProfile profile = _profile(
        <FlowPolicy>[_rule('a', mode: SelectorType.manual, pin: 'gone')],
        pools: <ExitPool>[_pool(pin: 'gone')],
      );
      final Map<String, dynamic> config = compileConfig(profile, _nodes);
      expect(_byTag(config, 'Proxy')['default'], 'HK 01');
      final List<CompileIssue> issues = validateCompileInputs(profile, _nodes);
      expect(issues.map((i) => i.code), contains('pool_pin_missing'));
    });
  });

  group('引擎接口', () {
    test('addFlowClassPolicy 新规则克隆模板池，模板不变', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(_profile(const <FlowPolicy>[]));
      engine.addFlowClassPolicy(FlowClass(
        id: 'class-new',
        name: '新规则',
        domainSuffixes: const <String>['new.example'],
      ));
      final FlowPolicy created =
          engine.profile.policies.firstWhere((p) => p.name == '新规则');
      final ExitPool clone = _dedicated(engine.profile, created.id);
      expect(created.poolId, clone.id);
      expect(created.hasDirectPin, isFalse);
      expect(clone.originPoolId, 'pool-proxy');
      expect(clone.name, '新规则');
      expect(engine.profile.poolById('pool-proxy')!.generatedByRule, isFalse);
    });

    test('updatePolicy 绑模板克隆、绑自己专属池原样、pin 往返不新建', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(_profile(
        <FlowPolicy>[_rule('a', name: '甲')],
        pools: <ExitPool>[
          _pool(mode: SelectorType.auto, pin: null),
          _pool(
              id: 'pool-other',
              name: 'Other',
              mode: SelectorType.smart,
              pin: null),
        ],
      ));
      // setProfile 经 fromJson 迁移：甲已绑专属池。
      final String dedicatedId = _dedicated(engine.profile, 'a').id;
      final int poolCount = engine.profile.pools.length;

      // 改单节点直达：保留专属池引用。
      engine.updatePolicy('a', selectedNodeId: 'jp1');
      FlowPolicy rule = engine.profile.policies.single;
      expect(rule.directNodeId, 'jp1');
      expect(rule.poolId, dedicatedId, reason: 'pin 时 poolId 保留专属池');
      expect(engine.profile.pools, hasLength(poolCount));

      // 切回池模式：重绑同一专属池，不新建。
      engine.updatePolicy('a', clearSelectedNodeId: true);
      rule = engine.profile.policies.single;
      expect(rule.hasDirectPin, isFalse);
      expect(rule.poolId, dedicatedId);
      expect(engine.profile.pools, hasLength(poolCount));

      // 绑自己专属池：原样绑定。
      engine.updatePolicy('a', poolId: dedicatedId);
      expect(engine.profile.policies.single.poolId, dedicatedId);
      expect(engine.profile.pools, hasLength(poolCount));

      // 改选另一模板池：原地覆盖专属池定义，身份不变、不新增。
      engine.updatePolicy('a', poolId: 'pool-other');
      rule = engine.profile.policies.single;
      expect(rule.poolId, dedicatedId);
      expect(engine.profile.pools, hasLength(poolCount));
      final ExitPool overwritten = engine.profile.poolById(dedicatedId)!;
      expect(overwritten.selectorType, SelectorType.smart);
      expect(overwritten.originPoolId, 'pool-other');
      expect(engine.profile.poolById('pool-other')!.selectorType,
          SelectorType.smart);
    });

    test('原直达无专属池：选模板克隆一次，之后 pin 往返不新建', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(_profile(
        <FlowPolicy>[
          _rule('a', poolId: null, mode: SelectorType.manual, pin: 'jp1'),
        ],
        pools: <ExitPool>[_pool(mode: SelectorType.auto, pin: null)],
      ));
      expect(engine.profile.policies.single.poolId, isNull);
      engine.updatePolicy('a', poolId: 'pool-proxy');
      FlowPolicy rule = engine.profile.policies.single;
      final String dedicatedId = _dedicated(engine.profile, 'a').id;
      expect(rule.poolId, dedicatedId);
      final int poolCount = engine.profile.pools.length;
      engine.updatePolicy('a', selectedNodeId: 'us1');
      engine.updatePolicy('a', clearSelectedNodeId: true);
      rule = engine.profile.policies.single;
      expect(rule.poolId, dedicatedId);
      expect(engine.profile.pools, hasLength(poolCount));
    });

    test('deletePolicy 连专属池一起删；被 final/其他规则引用则保留', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(_profile(<FlowPolicy>[
        _rule('a', name: '甲', mode: SelectorType.manual, pin: 'hk1'),
        _rule('b', name: '乙', mode: SelectorType.manual, pin: 'hk1'),
      ]));
      final String aPool = _dedicated(engine.profile, 'a').id;
      final String bPool = _dedicated(engine.profile, 'b').id;
      engine.deletePolicy('a');
      expect(engine.profile.poolById(aPool), isNull);
      expect(engine.profile.poolById(bPool), isNotNull);
      expect(engine.profile.poolById('pool-proxy'), isNotNull);

      // 专属池被设为 final：删规则保留池。
      final RoutingProfile withFinal = migrateProfileSimpleGroups(
        _profile(<FlowPolicy>[
          _rule('a', name: '甲', mode: SelectorType.manual, pin: 'hk1')
        ]),
      );
      final String dedicatedId = _dedicated(withFinal, 'a').id;
      final RoutingProfile removed = removePolicyWithDedicatedPool(
        withFinal.copyWith(finalPoolId: dedicatedId),
        'a',
      );
      expect(removed.poolById(dedicatedId), isNotNull);

      // 专属池被其他规则作 fallback：保留。
      final RoutingProfile withFallback = migrateProfileSimpleGroups(
        _profile(<FlowPolicy>[
          _rule('a', name: '甲', mode: SelectorType.manual, pin: 'hk1'),
          _rule('b', name: '乙', mode: SelectorType.manual, pin: 'hk1'),
        ]),
      );
      final String aDedicated = _dedicated(withFallback, 'a').id;
      final RoutingProfile removed2 = removePolicyWithDedicatedPool(
        withFallback.copyWith(
          policies: withFallback.policies
              .map((p) =>
                  p.id == 'b' ? p.copyWith(fallbackPoolId: aDedicated) : p)
              .toList(),
        ),
        'a',
      );
      expect(removed2.poolById(aDedicated), isNotNull);
    });

    test('duplicatePolicy 克隆专属池，新 origin，互不影响', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(_profile(<FlowPolicy>[
        _rule('a', name: '甲', mode: SelectorType.manual, pin: 'hk1'),
      ]));
      final String aPool = _dedicated(engine.profile, 'a').id;
      final FlowPolicy? copy = engine.duplicatePolicy('a');
      expect(copy, isNotNull);
      expect(copy!.name, '甲 副本');
      final ExitPool copyPool = _dedicated(engine.profile, copy.id);
      expect(copy.poolId, copyPool.id);
      expect(copyPool.id, isNot(aPool));
      expect(copyPool.originPoolId, aPool);
      expect(copyPool.name, '甲 副本');
      // 改副本专属池不影响原规则。
      engine.setPoolSelector(copyPool.id, selectorType: SelectorType.smart);
      expect(engine.profile.poolById(aPool)!.selectorType, SelectorType.manual);
      // 删副本连其专属池一起删，原池保留。
      engine.deletePolicy(copy.id);
      expect(engine.profile.poolById(copyPool.id), isNull);
      expect(engine.profile.poolById(aPool), isNotNull);
    });

    test('applyProfile 迁移克隆，重复 apply 不累积', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.applyProfile(_profile(<FlowPolicy>[
        _rule('smart', name: '智能', mode: SelectorType.smart),
        _rule('follow', name: '跟随', mode: SelectorType.manual, pin: 'hk1'),
      ]));
      expect(
          engine.profile.pools.where((p) => p.generatedByRule), hasLength(2));
      final int poolCount = engine.profile.pools.length;
      engine.applyProfile(engine.profile);
      expect(engine.profile.pools, hasLength(poolCount));
    });

    test('clonePoolForRule 公开接口：全复制且不改模板', () {
      final ExitPool template = _pool(mode: SelectorType.smart, pin: 'jp1');
      final ExitPool clone = clonePoolForRule(
        template: template,
        ruleId: 'r1',
        ruleName: '规则一',
        existingPools: <ExitPool>[template],
      );
      expect(clone.name, '规则一');
      expect(clone.selectorType, SelectorType.smart);
      expect(clone.selectedNodeId, 'jp1');
      expect(clone.originRuleId, 'r1');
      expect(clone.originPoolId, 'pool-proxy');
      expect(clone.generatedByRule, isTrue);
      expect(template.generatedByRule, isFalse);
    });
  });
  group('v2 对照与兼容', () {
    test('编译对照表：规则→outbound tag/类型/default 一一对应', () {
      final RoutingProfile migrated = migrateProfileSimpleGroups(
        _profile(<FlowPolicy>[
          _rule('r-auto', name: '自动', mode: SelectorType.auto),
          _rule('r-smart', name: '智能', mode: SelectorType.smart),
          _rule('r-manual', name: '手动', mode: SelectorType.manual, pin: 'hk1'),
          _rule('r-fail', name: '故障', mode: SelectorType.failover),
          _rule('r-lb', name: '均衡', mode: SelectorType.loadBalance),
          _rule('r-direct', name: '直达', mode: SelectorType.manual, pin: 'jp1'),
        ]),
      );
      final Map<String, dynamic> config = compileConfig(migrated, _nodes);
      // ruleId -> (route outbound, group type, group default)
      const Map<String, (String, String?, String?)> table =
          <String, (String, String?, String?)>{
        'r-auto': ('自动', 'urltest', null),
        'r-smart': ('智能', 'urltest', null),
        'r-manual': ('手动', 'selector', 'HK 01'),
        'r-fail': ('故障', 'urltest', null),
        'r-lb': ('均衡', 'urltest', null),
        'r-direct': ('JP 01', null, null),
      };
      table.forEach((String ruleId, (String, String?, String?) want) {
        expect(_routeOutbound(config, ruleId), want.$1, reason: ruleId);
        if (want.$2 != null) {
          expect(_byTag(config, want.$1)['type'], want.$2, reason: ruleId);
          expect(_byTag(config, want.$1)['default'], want.$3, reason: ruleId);
        }
      });
      expect((config['route'] as Map)['final'], 'Proxy');
      final List<String> tags =
          _outbounds(config).map((o) => o['tag'] as String).toList();
      expect(tags.toSet(), hasLength(tags.length),
          reason: '一池一 selector，tag 唯一');
    });

    test('旧 JSON 带 followPoolMode/lastPoolId 键：忽略且专属池保留', () {
      final RoutingProfile migrated = migrateProfileSimpleGroups(
        _profile(<FlowPolicy>[
          _rule('a', name: '甲', mode: SelectorType.smart),
          _rule('pin', name: '直达', mode: SelectorType.manual, pin: 'jp1'),
        ]),
      );
      final Map<String, dynamic> json =
          jsonDecode(jsonEncode(migrated.toJson())) as Map<String, dynamic>;
      for (final Object? raw in json['policies'] as List) {
        (raw as Map)['followPoolMode'] = true;
        raw['lastPoolId'] = 'pool-proxy';
      }
      final RoutingProfile loaded = RoutingProfile.fromJson(json);
      expect(loaded.pools.length, migrated.pools.length);
      expect(loaded.policies.first.poolId, migrated.policies.first.poolId);
      // 直达 pin 不因旧 follow 键被吞掉。
      expect(loaded.policies.last.directNodeId, 'jp1');
    });

    test('链池上的手动 pin 不变直达，整池克隆', () {
      final ExitPool chainPool = ExitPool(
        id: 'pool-chain',
        name: '代理链',
        nodeIds: const <String>['hk1', 'us1'],
        chainNodeIds: const <String>['hk1', 'us1'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'us1',
      );
      final RoutingProfile migrated = migrateProfileSimpleGroups(_profile(
        <FlowPolicy>[
          _rule('c',
              name: '链规则',
              poolId: 'pool-chain',
              mode: SelectorType.manual,
              pin: 'hk1'),
        ],
        pools: <ExitPool>[_pool(), chainPool],
      ));
      expect(migrated.policies.single.hasDirectPin, isFalse);
      expect(_dedicated(migrated, 'c').chainNodeIds, <String>['hk1', 'us1']);
    });

    test('复制直达 pin 规则：pin 复制、保留池克隆、删副本清池', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(_profile(<FlowPolicy>[
        _rule('a', name: '甲', mode: SelectorType.manual, pin: 'hk1'),
      ]));
      engine.updatePolicy('a', selectedNodeId: 'jp1');
      final String aPool = _dedicated(engine.profile, 'a').id;
      final FlowPolicy? copy = engine.duplicatePolicy('a');
      expect(copy!.directNodeId, 'jp1');
      final ExitPool copyPool = _dedicated(engine.profile, copy.id);
      expect(copy.poolId, copyPool.id);
      expect(copyPool.id, isNot(aPool));
      engine.deletePolicy(copy.id);
      expect(engine.profile.poolById(copyPool.id), isNull);
      expect(engine.profile.poolById(aPool), isNotNull);
      // 删直达规则连保留的专属池一起删。
      engine.deletePolicy('a');
      expect(engine.profile.poolById(aPool), isNull);
    });
    test('规则改名同步专属池名，冲突后缀不拦截', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(_profile(
        <FlowPolicy>[
          _rule('a', name: '甲', mode: SelectorType.manual, pin: 'hk1'),
          _rule('b', name: '乙', mode: SelectorType.manual, pin: 'hk1'),
        ],
      ));
      final String aPool = _dedicated(engine.profile, 'a').id;
      engine.updatePolicy('a', name: '丙');
      expect(engine.profile.policies.first.name, '丙');
      expect(engine.profile.poolById(aPool)!.name, '丙');
      // 改成与乙专属池同名：后缀，不弹框不拦截。
      engine.updatePolicy('a', name: '乙');
      expect(engine.profile.poolById(aPool)!.name, '乙 2');
      // 直达 pin 时改名同样同步保留的专属池。
      engine.updatePolicy('a', selectedNodeId: 'jp1');
      engine.updatePolicy('a', name: '丁');
      expect(engine.profile.poolById(aPool)!.name, '丁');
      expect(engine.profile.policies.first.directNodeId, 'jp1');
    });
  });
}
