/// Mode wording / follow-global fallback / chain degradation /
/// simple-group pool mode / DIRECT-REJECT specification
/// regressions: every surface must describe and compile the
/// same truth (urltest approximations named as such, fallback
/// really following the global final, broken chains failing
/// closed instead of skipping hops, pool mode changes moving
/// sharing rules without rewriting rule fields, direct
/// DIRECT/REJECT pins persisting).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/chain_hops.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/ui/widgets/pool_editor_sheet.dart'
    show poolSelectorModes;

ProxyNode _node(String id, {ProxyProtocol protocol = ProxyProtocol.vless}) =>
    ProxyNode(
      id: id,
      name: id,
      protocol: protocol,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

FlowPolicy _policy(
  String id,
  String poolId, {
  SelectorType selector = SelectorType.auto,
  String? selected,
  String? fallbackPoolId,
  bool fallbackDirect = false,
  List<ChainHop> chainHops = const <ChainHop>[],
}) =>
    FlowPolicy(
      id: id,
      name: id,
      flowClass: FlowClass(
          id: 'c-$id', name: id, domainSuffixes: <String>['$id.example']),
      poolId: poolId,
      selectorType: selector,
      selectedNodeId: selected,
      fallbackPoolId: fallbackPoolId,
      fallbackDirect: fallbackDirect,
      chainHops: chainHops,
    );

Map<String, dynamic> _ruleFor(Map<String, dynamic> config, String suffix) =>
    ((config['route'] as Map)['rules'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((r) =>
            r['domain_suffix'] is List &&
            (r['domain_suffix'] as List).contains(suffix));

List<Map<String, dynamic>> _outbounds(Map<String, dynamic> config) =>
    (config['outbounds'] as List).cast<Map<String, dynamic>>();

RoutingProfile _profile({
  required List<ExitPool> pools,
  required List<FlowPolicy> policies,
  String? finalPoolId,
  bool finalDirect = false,
}) =>
    RoutingProfile(
      id: 'p',
      name: 'p',
      pools: pools,
      policies: policies,
      finalPoolId: finalPoolId,
      finalDirect: finalDirect,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('mode wording is the urltest truth', () {
    test('smart / failover / load-balance hints claim no kernel magic', () {
      final Map<SelectorType, String> hints = <SelectorType, String>{
        for (final m in poolSelectorModes) m.$1: m.$3,
      };
      expect(hints[SelectorType.smart], contains('内核不做评分'));
      expect(hints[SelectorType.smart], contains('选延迟最低'));
      expect(hints[SelectorType.failover], contains('非按顺序转移'));
      expect(hints[SelectorType.failover], contains('不粘住第一个'));
      expect(hints[SelectorType.loadBalance], contains('不分摊连接'));
      for (final String hint in hints.values) {
        expect(hint, isNot(contains('分担流量')));
        expect(hint, isNot(contains('按延迟、失败率和抖动评分')));
      }
    });
  });

  group('follow-global fallback really follows the global final', () {
    final List<ExitPool> pools = <ExitPool>[
      ExitPool(id: 'empty', name: 'EmptyPool'),
      ExitPool(id: 'good', name: 'GoodPool', nodeIds: <String>['n1']),
    ];

    test('empty pool routes to the usable global final pool', () {
      final CompileResult result = compileConfigWithWarnings(
        _profile(
          pools: pools,
          policies: <FlowPolicy>[_policy('a', 'empty')],
          finalPoolId: 'good',
        ),
        <ProxyNode>[_node('n1')],
      );
      final Map<String, dynamic> rule = _ruleFor(result.config, 'a.example');
      expect(rule['action'], 'route');
      expect(rule['outbound'], 'GoodPool');
      expect(
        result.warnings.any((w) =>
            w.code == 'policy_pool_empty' &&
            w.message.contains('跟随全局兜底池「GoodPool」')),
        isTrue,
      );
    });

    test('empty pool follows a final-direct global', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(
          pools: pools,
          policies: <FlowPolicy>[_policy('a', 'empty')],
          finalDirect: true,
        ),
        <ProxyNode>[_node('n1')],
      );
      expect(_ruleFor(config, 'a.example')['outbound'], 'direct');
    });

    test('unusable global final rejects, never direct', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(
          pools: pools,
          policies: <FlowPolicy>[_policy('a', 'empty')],
          finalPoolId: 'empty',
        ),
        <ProxyNode>[_node('n1')],
      );
      final Map<String, dynamic> rule = _ruleFor(config, 'a.example');
      expect(rule['action'], 'reject');
      expect(rule.containsKey('outbound'), isFalse);
    });

    test('specified fallback pool missing/unusable rejects, not global', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(
          pools: pools,
          policies: <FlowPolicy>[
            _policy('a', 'empty', fallbackPoolId: 'gone'),
            _policy('b', 'empty', fallbackPoolId: 'empty'),
          ],
          finalPoolId: 'good',
        ),
        <ProxyNode>[_node('n1')],
      );
      expect(_ruleFor(config, 'a.example')['action'], 'reject');
      expect(_ruleFor(config, 'b.example')['action'], 'reject');
    });
  });

  group('chain hops never auto-degrade', () {
    test('chain pool with an invalid hop is unusable as a whole', () {
      final RoutingProfile profile = _profile(
        pools: <ExitPool>[
          ExitPool(
            id: 'chain',
            name: 'ChainPool',
            nodeIds: <String>['a', 'b'],
            chainNodeIds: <String>['missing', 'a', 'b'],
          ),
          ExitPool(id: 'good', name: 'GoodPool', nodeIds: <String>['a']),
        ],
        policies: <FlowPolicy>[_policy('a', 'chain')],
        finalPoolId: 'good',
      );
      final CompileResult result = compileConfigWithWarnings(
          profile, <ProxyNode>[_node('a'), _node('b')]);
      // Falls back to the global final; no partial chain clones,
      // no urltest over the mirrored members.
      expect(_ruleFor(result.config, 'a.example')['outbound'], 'GoodPool');
      expect(
        _outbounds(result.config)
            .where((o) => (o['tag'] as String).contains('链路')),
        isEmpty,
      );
      expect(_outbounds(result.config).where((o) => o['tag'] == 'ChainPool'),
          isEmpty,
          reason: 'broken chain emits no outbound');
      expect(result.warnings.map((w) => w.code), contains('chain_hop_missing'));
    });

    test('legacy rule selector over a chain pool is inert', () {
      final RoutingProfile profile = _profile(
        pools: <ExitPool>[
          ExitPool(
            id: 'chain',
            name: 'ChainPool',
            nodeIds: <String>['a', 'b'],
            chainNodeIds: <String>['a', 'b'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'b',
          ),
        ],
        policies: <FlowPolicy>[
          _policy('a', 'chain', selector: SelectorType.smart),
        ],
        finalPoolId: 'chain',
      );
      final Map<String, dynamic> config =
          compileConfig(profile, <ProxyNode>[_node('a'), _node('b')]);
      expect(_ruleFor(config, 'a.example')['outbound'], 'ChainPool');
      expect(
        _outbounds(config).where((o) => o['type'] == 'urltest'),
        isEmpty,
        reason: 'hops must not be regrouped as selectable members',
      );
    });

    test('node with a broken upstream hop is isolated, not dialed bare', () {
      final RoutingProfile profile = _profile(
        pools: <ExitPool>[
          ExitPool(id: 'pool', name: 'Pool', nodeIds: <String>['a', 'b']),
        ],
        policies: <FlowPolicy>[_policy('x', 'pool')],
        finalPoolId: 'pool',
      );
      final CompileResult result = compileConfigWithWarnings(
        profile,
        <ProxyNode>[_node('a'), _node('b')],
        chainHopsByNodeId: const <String, List<ChainHop>>{
          'a': <ChainHop>[ChainHop.node('gone'), ChainHop.node('b')],
        },
      );
      expect(
        _outbounds(result.config).where((o) => o['tag'] == 'a'),
        isEmpty,
      );
      final Map<String, dynamic> pool =
          _outbounds(result.config).firstWhere((o) => o['tag'] == 'Pool');
      expect(pool['outbounds'], <String>['b']);
      expect(result.warnings.map((w) => w.code), contains('node_front_broken'));
    });

    test('legacy detour to a missing front isolates the node', () {
      final RoutingProfile profile = _profile(
        pools: <ExitPool>[
          ExitPool(id: 'pool', name: 'Pool', nodeIds: <String>['a', 'b']),
        ],
        policies: <FlowPolicy>[_policy('x', 'pool')],
        finalPoolId: 'pool',
      );
      final Map<String, dynamic> config = compileConfig(
        profile,
        <ProxyNode>[_node('a'), _node('b')],
        detourByNodeId: const <String, String>{'a': 'gone'},
      );
      expect(_outbounds(config).where((o) => o['tag'] == 'a'), isEmpty);
    });

    test('sanitizeChainHops preserves invalid hops and says so', () {
      final List<ChainHop> stored = <ChainHop>[
        const ChainHop.pool('gone'),
        const ChainHop.node('also-gone'),
      ];
      final result = sanitizeChainHops(
        stored,
        pools: const <ExitPool>[],
        exitPoolId: 'exit',
        membersOf: (_) => const <ProxyNode>[],
        nodeById: (_) => null,
        nodeCandidates: const <ProxyNode>[],
      );
      expect(result.hops, stored);
      expect(result.notice, contains('没有自动改选'));
    });
  });

  group('pool mode change moves only that pool, rules untouched', () {
    EngineController engineWith() {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setNodes(<ProxyNode>[_node('n1'), _node('n2')]);
      engine.applyProfile(_profile(
        pools: <ExitPool>[
          ExitPool(id: 'pool', name: 'Pool', nodeIds: <String>['n1', 'n2']),
        ],
        policies: <FlowPolicy>[
          _policy('mirror', 'pool'),
          _policy('own-selector', 'pool', selector: SelectorType.failover),
          _policy('own-pin', 'pool',
              selector: SelectorType.manual, selected: 'n2'),
        ],
        finalPoolId: 'pool',
      ));
      return engine;
    }

    void expectRulesUntouched(EngineController engine) {
      // The template pool group moved; rule fields are never
      // rewritten. Migration already cloned every pool-bound
      // rule onto its own dedicated pool (mirror included) and
      // turned the manual pin into a direct pin, so none of
      // them moves with this template pool.
      expect(
          engine.profile.poolById('pool')!.selectorType, SelectorType.manual);
      expect(engine.profile.poolById('pool')!.selectedNodeId, 'n1');
      final Map<String, FlowPolicy> byId = <String, FlowPolicy>{
        for (final FlowPolicy p in engine.profile.policies) p.id: p,
      };
      expect(byId['mirror']!.hasDirectPin, isFalse);
      expect(byId['mirror']!.poolId, isNot('pool'));
      expect(engine.profile.poolById(byId['mirror']!.poolId)!.selectorType,
          SelectorType.auto,
          reason: 'mirror 的专属池不跟随模板池改模式');
      expect(byId['own-selector']!.hasDirectPin, isFalse);
      expect(byId['own-selector']!.poolId, isNot('pool'));
      expect(
          engine.profile.poolById(byId['own-selector']!.poolId)!.selectorType,
          SelectorType.failover);
      expect(byId['own-pin']!.directNodeId, 'n2');
    }

    test('setPoolSelector moves the group, not rule fields', () {
      final EngineController engine = engineWith();
      engine.setPoolSelector('pool',
          selectorType: SelectorType.manual, selectedNodeId: 'n1');
      expectRulesUntouched(engine);
    });

    test('upsertPool (pool editor save) follows the same rule', () {
      final EngineController engine = engineWith();
      engine.upsertPool(engine.profile.poolById('pool')!.copyWith(
            selectorType: SelectorType.manual,
            selectedNodeId: 'n1',
          ));
      expectRulesUntouched(engine);
    });

    test('chain pool selector/exclusion edits are no-ops', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setNodes(<ProxyNode>[_node('n1'), _node('n2')]);
      engine.applyProfile(_profile(
        pools: <ExitPool>[
          ExitPool(
            id: 'chain',
            name: 'Chain',
            nodeIds: <String>['n1', 'n2'],
            chainNodeIds: <String>['n1', 'n2'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'n2',
          ),
        ],
        policies: <FlowPolicy>[_policy('a', 'chain')],
        finalPoolId: 'chain',
      ));
      engine.setPoolSelector('chain',
          selectorType: SelectorType.auto, selectedNodeId: null);
      engine.setPoolNodeExcluded('chain', 'n1', true);
      final ExitPool chain = engine.profile.poolById('chain')!;
      expect(chain.selectorType, SelectorType.manual);
      expect(chain.selectedNodeId, 'n2');
      expect(chain.excludedNodeIds, isEmpty);
      expect(engine.currentExitOf(chain).node?.id, 'n2');
    });
  });

  group('DIRECT / REJECT specification persists and compiles', () {
    test('pool manual DIRECT pin routes direct; REJECT pin rejects', () {
      RoutingProfile profileWith(String pin) => _profile(
            pools: <ExitPool>[
              ExitPool(
                id: 'pool',
                name: 'Pool',
                nodeIds: <String>['n1'],
                includeDirect: true,
                includeReject: true,
                selectorType: SelectorType.manual,
                selectedNodeId: pin,
              ),
              ExitPool(id: 'good', name: 'Good', nodeIds: <String>['n1']),
            ],
            policies: <FlowPolicy>[
              _policy('a', 'pool',
                  selector: SelectorType.manual, selected: pin),
            ],
            finalPoolId: 'good',
          );
      final Map<String, dynamic> direct =
          compileConfig(profileWith(kDirectMemberId), <ProxyNode>[_node('n1')]);
      final Map<String, dynamic> pool =
          _outbounds(direct).firstWhere((o) => o['tag'] == 'Pool');
      expect(pool['default'], 'direct');
      // The rule's own DIRECT pin is a direct route.
      expect(_ruleFor(direct, 'a.example')['outbound'], 'direct');

      final Map<String, dynamic> reject =
          compileConfig(profileWith(kRejectMemberId), <ProxyNode>[_node('n1')]);
      expect(_ruleFor(reject, 'a.example')['action'], 'reject');
    });

    test('direct DIRECT/REJECT pins compile as specified', () {
      final RoutingProfile profile = _profile(
        pools: <ExitPool>[
          ExitPool(
            id: 'pool',
            name: 'Pool',
            nodeIds: <String>['n1'],
            includeDirect: true,
            includeReject: true,
          ),
        ],
        policies: <FlowPolicy>[
          _policy('a', 'pool',
              selector: SelectorType.manual, selected: kDirectMemberId),
          _policy('b', 'pool',
              selector: SelectorType.manual, selected: kRejectMemberId),
        ],
        finalPoolId: 'pool',
      );
      final Map<String, dynamic> config =
          compileConfig(profile, <ProxyNode>[_node('n1')]);
      expect(_ruleFor(config, 'a.example')['outbound'], 'direct');
      expect(_ruleFor(config, 'b.example')['action'], 'reject');
    });

    test('direct DIRECT pin needs no pool DIRECT member', () {
      final RoutingProfile profile = _profile(
        pools: <ExitPool>[
          ExitPool(id: 'pool', name: 'Pool', nodeIds: <String>['n1']),
          ExitPool(id: 'good', name: 'Good', nodeIds: <String>['n1']),
        ],
        policies: <FlowPolicy>[
          _policy('a', 'pool',
              selector: SelectorType.manual, selected: kDirectMemberId),
        ],
        finalPoolId: 'good',
      );
      final Map<String, dynamic> config =
          compileConfig(profile, <ProxyNode>[_node('n1')]);
      expect(_ruleFor(config, 'a.example')['outbound'], 'direct');
    });
  });
}
