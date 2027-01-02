// 出口池链式代理（ExitPool.frontChainHops）：池成员克隆经前置跳
// 拨号，模式/手动固定保留；none 剥自带前置、尾 inherit 带上；
// 失效跳（不存在/WireGuard/重复/自引用/跨池成环）整池
// fail-closed 不出 outbound；池被当作规则链一跳、或规则链叠加
// 出口池前置时都不绕过；direct 成员在具体跳时不静默绕过。
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/chain_hops.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';

ProxyNode _node(
  String id, {
  ProxyProtocol protocol = ProxyProtocol.vless,
}) =>
    ProxyNode(
      id: id,
      name: id,
      protocol: protocol,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
    );

FlowPolicy _policy({List<ChainHop>? chainHops, String poolId = 'exit'}) =>
    FlowPolicy(
      id: 'pol1',
      name: '流媒体',
      flowClass:
          FlowClass(id: 'c1', name: '流媒体', domainSuffixes: ['netflix.com']),
      poolId: poolId,
      chainHops: chainHops,
    );

RoutingProfile _profile({
  required List<ExitPool> pools,
  FlowPolicy? policy,
  String finalPoolId = 'exit',
}) =>
    RoutingProfile(
      id: 'p1',
      name: 'test',
      pools: pools,
      policies: [policy ?? _policy()],
      finalPoolId: finalPoolId,
    );

List<Map<dynamic, dynamic>> _outbounds(Map<String, dynamic> config) =>
    (config['outbounds'] as List<dynamic>)
        .whereType<Map<dynamic, dynamic>>()
        .toList();

Map<dynamic, dynamic>? _byTag(Map<String, dynamic> config, String tag) {
  for (final Map<dynamic, dynamic> o in _outbounds(config)) {
    if (o['tag'] == tag) return o;
  }
  return null;
}

/// Servers along the detour chain starting at [tag] (exit first,
/// first hop last). Stops at groups/direct.
List<String> _detourServers(Map<String, dynamic> config, String tag) {
  final List<String> servers = <String>[];
  String? cursor = tag;
  final Set<String> seen = <String>{};
  while (cursor != null && seen.add(cursor)) {
    final Map<dynamic, dynamic>? outbound = _byTag(config, cursor);
    if (outbound == null) break;
    final Object? server = outbound['server'];
    if (server is String) servers.add(server);
    cursor = outbound['detour'] as String?;
  }
  return servers;
}

bool _routeRejects(Map<String, dynamic> config) {
  final List<dynamic> rules =
      (config['route'] as Map)['rules'] as List<dynamic>;
  return rules.any((r) =>
      r is Map &&
      r['action'] == 'reject' &&
      (r['domain_suffix'] as List?)?.contains('netflix.com') == true);
}

String _firstMemberTag(Map<String, dynamic> config, String groupTag) =>
    (_byTag(config, groupTag)!['outbounds'] as List).first as String;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('model', () {
    test('JSON round-trip; empty omitted; copyWith clear; identity/clone keep',
        () {
      final ExitPool pool = ExitPool(
        id: 'exit',
        name: '出口',
        nodeIds: ['a'],
        frontChainHops: const <ChainHop>[
          ChainHop.node('b'),
          ChainHop.pool('front'),
          ChainHop.inherit(),
        ],
      );
      final Map<String, dynamic> json = pool.toJson();
      expect(json.containsKey('frontChainHops'), isTrue);
      final ExitPool back = ExitPool.fromJson(json);
      expect(back.frontChainHops.map((ChainHop h) => h.encode),
          pool.frontChainHops.map((ChainHop h) => h.encode));
      expect(back.frontHopPoolIds, <String>['front']);
      expect(back.frontHopNodeIds, <String>['b']);

      final ExitPool off = pool.copyWith(frontChainHops: const <ChainHop>[]);
      expect(off.frontChainEnabled, isFalse);
      expect(off.toJson().containsKey('frontChainHops'), isFalse);
      expect(pool.copyWith(name: '改名').frontChainHops, hasLength(3));
      expect(pool.copyWithIdentity(id: 'x').frontChainHops, hasLength(3));

      final ExitPool clone = clonePoolForRule(
        template: pool,
        ruleId: 'pol1',
        ruleName: '流媒体',
        existingPools: [pool],
      );
      expect(clone.frontChainHops.map((ChainHop h) => h.encode),
          pool.frontChainHops.map((ChainHop h) => h.encode));

      final ExitPool legacy = ExitPool.fromJson(<String, dynamic>{
        'id': 'exit',
        'name': '出口',
        'nodeIds': ['a'],
      });
      expect(legacy.frontChainEnabled, isFalse);
    });

    test('front pool counts as referenced; rootless cycle is unused', () {
      final ExitPool front = ExitPool(id: 'front', name: '前置', nodeIds: ['c']);
      final RoutingProfile profile = _profile(pools: <ExitPool>[
        ExitPool(
          id: 'exit',
          name: '出口',
          nodeIds: ['a'],
          frontChainHops: const <ChainHop>[ChainHop.pool('front')],
        ),
        front,
      ]);
      expect(profile.poolReferenceCount('front'), greaterThan(0));
      expect(profile.isPoolReferenced('front'), isTrue);
      expect(profile.isUnusedPool(front), isFalse);
      expect(profile.isPoolNotCompiled(front), isFalse);

      final ExitPool a = ExitPool(
        id: 'a-pool',
        name: 'A池',
        nodeIds: ['a'],
        frontChainHops: const <ChainHop>[ChainHop.pool('b-pool')],
      );
      final ExitPool b = ExitPool(
        id: 'b-pool',
        name: 'B池',
        nodeIds: ['c'],
        frontChainHops: const <ChainHop>[ChainHop.pool('a-pool')],
      );
      final RoutingProfile cyclic = _profile(
        pools: <ExitPool>[
          ExitPool(id: 'exit', name: '出口', nodeIds: ['a']),
          a,
          b,
        ],
      );
      // Nothing routes through the cycle: both are unused
      // residue, not kept alive by referencing each other.
      expect(cyclic.isUnusedPool(a), isTrue);
      expect(cyclic.isUnusedPool(b), isTrue);
    });

    test('deletePool refuses a pool another pool fronts through', () {
      final EngineController engine = EngineController(app: AppController());
      engine.applyProfile(_profile(pools: <ExitPool>[
        ExitPool(
          id: 'exit',
          name: '出口',
          nodeIds: ['a'],
          frontChainHops: const <ChainHop>[ChainHop.pool('front')],
        ),
        ExitPool(id: 'front', name: '前置', nodeIds: ['c']),
      ]));
      expect(engine.deletePool('front'), isFalse);
      expect(engine.profile.poolById('front'), isNotNull);
    });
  });

  group('compiler pool front chain', () {
    test('node hop: member clones detour via it, urltest mode kept', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a', 'e'],
            frontChainHops: const <ChainHop>[ChainHop.node('b')],
          ),
        ]),
        [_node('a'), _node('b'), _node('e')],
      );
      final Map<dynamic, dynamic> group = _byTag(config, '出口')!;
      expect(group['type'], 'urltest');
      final List<dynamic> members = group['outbounds'] as List<dynamic>;
      expect(members, hasLength(2));
      expect(_detourServers(config, members.first as String),
          <String>['a.example.com', 'b.example.com']);
      expect(_detourServers(config, members.last as String),
          <String>['e.example.com', 'b.example.com']);
      expect(_routeRejects(config), isFalse);
    });

    test('pool hop: member clones detour via the front pool group', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a'],
            frontChainHops: const <ChainHop>[ChainHop.pool('front')],
          ),
          ExitPool(id: 'front', name: '前置', nodeIds: ['c']),
        ]),
        [_node('a'), _node('c')],
      );
      final String clone = _firstMemberTag(config, '出口');
      expect(_byTag(config, clone)!['detour'], '前置');
      expect(_firstMemberTag(config, '前置'), 'c');
      expect(_routeRejects(config), isFalse);
    });

    test('manual mode and pin are kept on the clones', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a', 'e'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'e',
            frontChainHops: const <ChainHop>[ChainHop.node('b')],
          ),
        ]),
        [_node('a'), _node('b'), _node('e')],
      );
      final Map<dynamic, dynamic> group = _byTag(config, '出口')!;
      expect(group['type'], 'selector');
      expect(_detourServers(config, group['default'] as String),
          <String>['e.example.com', 'b.example.com']);
    });

    test('none strips own front; tail inherit inserts it', () {
      Map<String, dynamic> config = compileConfig(
        _profile(pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a'],
            frontChainHops: const <ChainHop>[ChainHop.none()],
          ),
        ]),
        [_node('a'), _node('d')],
        detourByNodeId: <String, String>{'a': 'd'},
      );
      final String clone = _firstMemberTag(config, '出口');
      expect(_byTag(config, clone)!.containsKey('detour'), isFalse);
      expect(_byTag(config, 'a')!['detour'], 'd');

      config = compileConfig(
        _profile(pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a'],
            frontChainHops: const <ChainHop>[
              ChainHop.node('b'),
              ChainHop.inherit(),
            ],
          ),
        ]),
        [_node('a'), _node('b'), _node('d')],
        detourByNodeId: <String, String>{'a': 'd'},
      );
      expect(_detourServers(config, _firstMemberTag(config, '出口')),
          <String>['a.example.com', 'd.example.com', 'b.example.com']);
    });

    test('closing the front chain restores the ordinary pool', () {
      final ExitPool pool = ExitPool(
        id: 'exit',
        name: '出口',
        nodeIds: ['a'],
        frontChainHops: const <ChainHop>[ChainHop.node('b')],
      );
      final Map<String, dynamic> config = compileConfig(
        _profile(pools: <ExitPool>[
          pool.copyWith(frontChainHops: const <ChainHop>[]),
        ]),
        [_node('a'), _node('b'), _node('d')],
        detourByNodeId: <String, String>{'a': 'd'},
      );
      expect(_firstMemberTag(config, '出口'), 'a');
      expect(_byTag(config, 'a')!['detour'], 'd');
      // b is referenced by nothing now and pruned.
      expect(_byTag(config, 'b'), isNull);
    });

    test('invalid hops fail the whole pool closed with a warning', () {
      final List<(List<ChainHop>, List<ProxyNode>)> cases =
          <(List<ChainHop>, List<ProxyNode>)>[
        (const <ChainHop>[ChainHop.node('gone')], [_node('a')]),
        (
          const <ChainHop>[ChainHop.node('wg')],
          [_node('a'), _node('wg', protocol: ProxyProtocol.wireguard)]
        ),
        (
          const <ChainHop>[ChainHop.node('b'), ChainHop.node('b')],
          [_node('a'), _node('b')]
        ),
        (const <ChainHop>[ChainHop.pool('exit')], [_node('a')]),
        (const <ChainHop>[ChainHop.pool('gone')], [_node('a')]),
        (
          const <ChainHop>[ChainHop.pool('front'), ChainHop.pool('front')],
          [_node('a'), _node('c')]
        ),
      ];
      for (final (List<ChainHop> hops, List<ProxyNode> nodes) in cases) {
        final CompileResult result = compileConfigWithWarnings(
          _profile(pools: <ExitPool>[
            ExitPool(
              id: 'exit',
              name: '出口',
              nodeIds: ['a'],
              frontChainHops: hops,
            ),
            ExitPool(id: 'front', name: '前置', nodeIds: ['c']),
          ]),
          nodes,
        );
        final String reason = hops.map((ChainHop h) => h.encode).join();
        expect(_byTag(result.config, '出口'), isNull, reason: reason);
        expect(_routeRejects(result.config), isTrue, reason: reason);
        expect(
          result.warnings
              .any((CompileIssue i) => i.code == 'pool_front_chain_invalid'),
          isTrue,
          reason: reason,
        );
      }
    });

    test('cross-pool front cycle A→B→A fails closed', () {
      final CompileResult result = compileConfigWithWarnings(
        _profile(pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a'],
            frontChainHops: const <ChainHop>[ChainHop.pool('front')],
          ),
          ExitPool(
            id: 'front',
            name: '前置',
            nodeIds: ['c'],
            frontChainHops: const <ChainHop>[ChainHop.pool('exit')],
          ),
        ]),
        [_node('a'), _node('c')],
      );
      expect(_byTag(result.config, '出口'), isNull);
      expect(_byTag(result.config, '前置'), isNull);
      expect(_routeRejects(result.config), isTrue);
      expect(
        result.warnings
            .any((CompileIssue i) => i.code == 'pool_front_chain_invalid'),
        isTrue,
      );
    });

    test('rule chain stacks on the exit pool front, never bypasses', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(
          pools: <ExitPool>[
            ExitPool(
              id: 'exit',
              name: '出口',
              nodeIds: ['a'],
              frontChainHops: const <ChainHop>[ChainHop.node('b')],
            ),
          ],
          policy: _policy(chainHops: const <ChainHop>[ChainHop.node('x')]),
        ),
        [_node('a'), _node('b'), _node('x')],
      );
      final String clone = _firstMemberTag(config, '流媒体二跳');
      expect(_detourServers(config, clone),
          <String>['a.example.com', 'b.example.com', 'x.example.com']);

      // The same hop in both lists is a cycle, not a double dial.
      final Map<String, dynamic> dup = compileConfig(
        _profile(
          pools: <ExitPool>[
            ExitPool(
              id: 'exit',
              name: '出口',
              nodeIds: ['a'],
              frontChainHops: const <ChainHop>[ChainHop.node('b')],
            ),
          ],
          policy: _policy(chainHops: const <ChainHop>[ChainHop.node('b')]),
        ),
        [_node('a'), _node('b')],
      );
      expect(_byTag(dup, '流媒体二跳'), isNull);
      expect(_routeRejects(dup), isTrue);
    });

    test('pool as a later rule hop stacks its front on the clones', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(
          pools: <ExitPool>[
            ExitPool(id: 'exit', name: '出口', nodeIds: ['e']),
            ExitPool(
              id: 'mid',
              name: '中转',
              nodeIds: ['a'],
              frontChainHops: const <ChainHop>[ChainHop.node('b')],
            ),
          ],
          policy: _policy(chainHops: const <ChainHop>[
            ChainHop.node('x'),
            ChainHop.pool('mid'),
          ]),
        ),
        [_node('a'), _node('b'), _node('e'), _node('x')],
      );
      final Map<dynamic, dynamic> stage2 = _byTag(config, '流媒体跳2·中转')!;
      final String memberClone = (stage2['outbounds'] as List).first as String;
      expect(_detourServers(config, memberClone),
          <String>['a.example.com', 'b.example.com', 'x.example.com']);
    });

    test('pool as first rule hop dials through its fronted group', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(
          pools: <ExitPool>[
            ExitPool(id: 'exit', name: '出口', nodeIds: ['e']),
            ExitPool(
              id: 'mid',
              name: '中转',
              nodeIds: ['a'],
              frontChainHops: const <ChainHop>[ChainHop.node('b')],
            ),
          ],
          policy: _policy(chainHops: const <ChainHop>[ChainHop.pool('mid')]),
        ),
        [_node('a'), _node('b'), _node('e')],
      );
      final String clone = _firstMemberTag(config, '流媒体二跳');
      expect(_byTag(config, clone)!['detour'], '中转');
      expect(_detourServers(config, _firstMemberTag(config, '中转')),
          <String>['a.example.com', 'b.example.com']);
    });

    test('direct member cannot bypass a concrete front', () {
      Map<String, dynamic> config = compileConfig(
        _profile(pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a'],
            includeDirect: true,
            frontChainHops: const <ChainHop>[ChainHop.node('b')],
          ),
        ]),
        [_node('a'), _node('b')],
      );
      expect(_byTag(config, '出口')!['outbounds'] as List,
          isNot(contains(kDirectTag)));

      // Manual DIRECT pin + concrete front: fail closed.
      config = compileConfig(
        _profile(pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a'],
            includeDirect: true,
            selectorType: SelectorType.manual,
            selectedNodeId: kDirectMemberId,
            frontChainHops: const <ChainHop>[ChainHop.node('b')],
          ),
        ]),
        [_node('a'), _node('b')],
      );
      expect(_byTag(config, '出口'), isNull);
      expect(_routeRejects(config), isTrue);
    });

    test('WireGuard members drop out of a fronted group', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a', 'wg'],
            frontChainHops: const <ChainHop>[ChainHop.node('b')],
          ),
        ]),
        [
          _node('a'),
          _node('b'),
          _node('wg', protocol: ProxyProtocol.wireguard),
        ],
      );
      expect(_byTag(config, '出口')!['outbounds'] as List, hasLength(1));
    });

    test('chain pool front dials before the chain itself', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a', 'e'],
            chainNodeIds: ['a', 'e'],
            frontChainHops: const <ChainHop>[ChainHop.node('b')],
          ),
        ]),
        [_node('a'), _node('b'), _node('e')],
      );
      final Map<dynamic, dynamic> group = _byTag(config, '出口')!;
      expect(_detourServers(config, group['default'] as String),
          <String>['e.example.com', 'a.example.com', 'b.example.com']);
    });

    test('node upstream through a broken-front pool isolates the node', () {
      final CompileResult result = compileConfigWithWarnings(
        _profile(pools: <ExitPool>[
          ExitPool(id: 'exit', name: '出口', nodeIds: ['a']),
          ExitPool(
            id: 'front',
            name: '前置',
            nodeIds: ['c'],
            frontChainHops: const <ChainHop>[ChainHop.node('gone')],
          ),
        ]),
        [_node('a'), _node('c')],
        chainHopsByNodeId: const <String, List<ChainHop>>{
          'a': <ChainHop>[ChainHop.pool('front')],
        },
      );
      expect(_byTag(result.config, 'a'), isNull);
      expect(
        result.warnings.any((CompileIssue i) => i.code == 'node_front_broken'),
        isTrue,
      );
    });
  });

  group('chain_hops UI validation', () {
    test('broken-front pool cannot be a hop; cross-pool cycle blocked', () {
      final List<ProxyNode> nodes = [_node('a'), _node('c')];
      ProxyNode? nodeById(String? id) =>
          nodes.where((ProxyNode n) => n.id == id).firstOrNull;
      final ExitPool broken = ExitPool(
        id: 'front',
        name: '前置',
        nodeIds: ['c'],
        frontChainHops: const <ChainHop>[ChainHop.node('gone')],
      );
      expect(
        chainPoolBlockReason(
          broken,
          exitPoolId: 'exit',
          members: [_node('c')],
          nodeById: nodeById,
        ),
        isNotNull,
      );

      final ExitPool exit = ExitPool(id: 'exit', name: '出口', nodeIds: ['a']);
      final ExitPool mid = ExitPool(
        id: 'mid',
        name: '中转',
        nodeIds: ['c'],
        frontChainHops: const <ChainHop>[ChainHop.pool('exit')],
      );
      // mid fronts through the exit pool itself: choosing it
      // as a hop for exit would cycle.
      expect(
        chainHopsError(
          const <ChainHop>[ChainHop.pool('mid')],
          pools: [exit, mid],
          exitPoolId: 'exit',
          membersOf: (ExitPool pool) => [_node('c')],
          nodeById: nodeById,
          nodeCandidates: nodes,
        ),
        isNotNull,
      );
      expect(chainFrontReachablePoolIds(mid, [exit, mid]), <String>{'exit'});
    });
  });
}
