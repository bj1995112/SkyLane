import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';

ProxyNode _node(
  String id, {
  String? name,
  ProxyProtocol protocol = ProxyProtocol.vless,
}) =>
    ProxyNode(
      id: id,
      name: name ?? id,
      protocol: protocol,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
    );

RoutingProfile _profileWith(ExitPool pool) => RoutingProfile(
      id: 'p1',
      name: 'test',
      pools: <ExitPool>[pool],
      finalPoolId: pool.id,
    );

List<Map<dynamic, dynamic>> _outbounds(Map<String, dynamic> config) =>
    (config['outbounds'] as List<dynamic>)
        .whereType<Map<dynamic, dynamic>>()
        .toList();

Map<dynamic, dynamic> _byTag(Map<String, dynamic> config, String tag) =>
    _outbounds(config).firstWhere((Map<dynamic, dynamic> o) => o['tag'] == tag);

void main() {
  group('ExitPool.chainNodeIds JSON', () {
    test('round-trips hop order; copyWith replaces and preserves', () {
      final ExitPool pool = ExitPool(
        id: 'pool-chain',
        name: '链池',
        nodeIds: <String>['a', 'b'],
        chainNodeIds: <String>['a', 'b'],
      );
      final ExitPool back = ExitPool.fromJson(pool.toJson());
      expect(back.chainNodeIds, <String>['a', 'b']);
      expect(back.isChain, isTrue);

      expect(pool.copyWith(name: '改名').chainNodeIds, <String>['a', 'b']);
      expect(
        pool.copyWith(chainNodeIds: <String>['b']).chainNodeIds,
        <String>['b'],
      );
      expect(pool.copyWith(chainNodeIds: <String>[]).isChain, isFalse);
    });

    test('old JSON without the key loads as an ordinary pool', () {
      final ExitPool pool = ExitPool.fromJson(<String, dynamic>{
        'id': 'pool-old',
        'name': '旧池',
        'nodeIds': <String>['a'],
      });
      expect(pool.chainNodeIds, isEmpty);
      expect(pool.isChain, isFalse);
      // Ordinary pools serialise without the key, as before.
      expect(pool.toJson().containsKey('chainNodeIds'), isFalse);
    });
  });

  group('chain pool compilation', () {
    test('two hops: clones detour in order, pool selects the exit', () {
      final ExitPool pool = ExitPool(
        id: 'pool-chain',
        name: '链池',
        nodeIds: <String>['a', 'b'],
        chainNodeIds: <String>['a', 'b'],
      );
      final Map<String, dynamic> config = compileConfig(
        _profileWith(pool),
        <ProxyNode>[_node('a'), _node('b'), _node('c')],
        // Global per-node detours must not leak into the clones:
        // hop 1 stays direct-dialed, hop 2 detours via hop 1 only.
        detourByNodeId: <String, String>{'a': 'c', 'b': 'c'},
      );

      final Map<dynamic, dynamic> poolOut = _byTag(config, '链池');
      expect(poolOut['type'], 'selector');
      expect(poolOut['outbounds'], <String>['链池链路2']);
      expect(poolOut['default'], '链池链路2');

      final Map<dynamic, dynamic> hop1 = _byTag(config, '链池链路1');
      expect(hop1['server'], 'a.example.com');
      expect(hop1.containsKey('detour'), isFalse);

      final Map<dynamic, dynamic> hop2 = _byTag(config, '链池链路2');
      expect(hop2['server'], 'b.example.com');
      expect(hop2['detour'], '链池链路1');

      // The nodes' own outbounds keep their global detours.
      expect(_byTag(config, 'a')['detour'], 'c');
      expect(_byTag(config, 'b')['detour'], 'c');

      // Every outbound tag is unique.
      final List<dynamic> tags = _outbounds(config)
          .map((Map<dynamic, dynamic> o) => o['tag'])
          .toList();
      expect(tags.toSet().length, tags.length);
    });

    test('single usable hop still compiles as a chain', () {
      final ExitPool pool = ExitPool(
        id: 'pool-chain',
        name: '链池',
        nodeIds: <String>['a'],
        chainNodeIds: <String>['a'],
      );
      final Map<String, dynamic> config =
          compileConfig(_profileWith(pool), <ProxyNode>[_node('a')]);

      final Map<dynamic, dynamic> poolOut = _byTag(config, '链池');
      expect(poolOut['type'], 'selector');
      expect(poolOut['default'], '链池链路1');
      expect(_byTag(config, '链池链路1').containsKey('detour'), isFalse);
    });

    test('any invalid hop breaks the whole chain, no skipping', () {
      final ExitPool pool = ExitPool(
        id: 'pool-chain',
        name: '链池',
        nodeIds: <String>['a', 'b'],
        chainNodeIds: <String>['missing', 'a', 'wg', 'a', 'b'],
      );
      final CompileResult result = compileConfigWithWarnings(
        _profileWith(pool),
        <ProxyNode>[
          _node('a'),
          _node('b'),
          _node('wg', protocol: ProxyProtocol.wireguard),
        ],
      );
      final Map<String, dynamic> config = result.config;
      // Broken chain emits no outbound; final rejects instead
      // of dialing a partial chain or the mirrored members.
      expect(
          _outbounds(config)
              .where((Map<dynamic, dynamic> o) => o['tag'] == '链池'),
          isEmpty);
      expect(
        _outbounds(config).where(
            (Map<dynamic, dynamic> o) => (o['tag'] as String).contains('链路')),
        isEmpty,
      );
      final List<dynamic> rules =
          (config['route'] as Map)['rules'] as List<dynamic>;
      expect((rules.last as Map)['action'], 'reject');
      expect(result.warnings.map((w) => w.code), contains('chain_hop_missing'));
    });

    test('all hops invalid does not fall back to ordinary pool logic', () {
      final ExitPool pool = ExitPool(
        id: 'pool-chain',
        name: '链池',
        nodeIds: <String>['a', 'b'],
        chainNodeIds: <String>['missing', 'wg'],
      );
      final Map<String, dynamic> config = compileConfig(
        _profileWith(pool),
        <ProxyNode>[
          _node('a'),
          _node('b'),
          _node('wg', protocol: ProxyProtocol.wireguard),
        ],
      );
      expect(
          _outbounds(config)
              .where((Map<dynamic, dynamic> o) => o['tag'] == '链池'),
          isEmpty);
      expect(
        _outbounds(config).where(
            (Map<dynamic, dynamic> o) => (o['tag'] as String).contains('链路')),
        isEmpty,
      );
    });

    test('clone tags stay unique when a node name collides', () {
      final ExitPool pool = ExitPool(
        id: 'pool-chain',
        name: '链池',
        nodeIds: <String>['a', 'b'],
        chainNodeIds: <String>['a', 'b'],
      );
      final List<ProxyNode> nodes = <ProxyNode>[
        _node('a'),
        _node('b'),
        _node('x', name: '链池链路1'),
      ];

      // Unreferenced-node pruning: x is in no pool/chain/detour, so
      // it never compiles into an outbound and cannot claim the
      // clone's tag — the clone keeps the plain tag, unsuffixed.
      final Map<String, dynamic> pruned = compileConfig(
        _profileWith(pool),
        nodes,
      );
      final List<dynamic> prunedTags = _outbounds(pruned)
          .map((Map<dynamic, dynamic> o) => o['tag'])
          .toList();
      expect(prunedTags.toSet().length, prunedTags.length);
      expect(
        _outbounds(pruned)
            .where((Map<dynamic, dynamic> o) => o['server'] == 'x.example.com'),
        isEmpty,
      );
      expect(_byTag(pruned, '链池')['default'], '链池链路2');
      expect(_byTag(pruned, '链池链路2')['detour'], '链池链路1');
      expect(_byTag(pruned, '链池链路1')['server'], 'a.example.com');

      // Referenced collision: once x joins a pool its outbound is
      // emitted under its own name, so the clone tag is suffixed
      // and references point at the claimed (suffixed) tag.
      final RoutingProfile profile = RoutingProfile(
        id: 'p1',
        name: 'test',
        pools: <ExitPool>[
          pool,
          ExitPool(id: 'other', name: '其他池', nodeIds: <String>['x']),
        ],
        finalPoolId: pool.id,
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'pol-other',
            name: 'pol-other',
            flowClass: FlowClass(
              id: 'c-other',
              name: 'c-other',
              domainSuffixes: const <String>['other.example'],
            ),
            poolId: 'other',
            sharedExit: true,
          ),
        ],
      );
      final Map<String, dynamic> config = compileConfig(profile, nodes);
      final List<dynamic> tags = _outbounds(config)
          .map((Map<dynamic, dynamic> o) => o['tag'])
          .toList();
      expect(tags.toSet().length, tags.length);
      expect(_byTag(config, '链池链路1')['server'], 'x.example.com');
      expect(_byTag(config, '链池')['default'], '链池链路2');
      expect(_byTag(config, '链池链路2')['detour'], '链池链路1 #2');
      expect(_byTag(config, '链池链路1 #2')['server'], 'a.example.com');
    });
  });

  group('policy second hop', () {
    test('clones detour through chain pool and rule points at selector', () {
      final ExitPool exit = ExitPool(id: 'exit', name: '出口', nodeIds: ['a']);
      final ExitPool front = ExitPool(id: 'front', name: '前置', nodeIds: ['b']);
      final FlowPolicy policy = FlowPolicy(
        id: 'pol1',
        name: '流媒体',
        flowClass:
            FlowClass(id: 'c1', name: '流媒体', domainSuffixes: ['netflix.com']),
        poolId: 'exit',
        chainPoolId: 'front',
        logHits: false,
      );
      final RoutingProfile profile = RoutingProfile(
        id: 'p1',
        name: 'test',
        pools: [exit, front],
        policies: [policy],
        finalPoolId: 'exit',
      );
      final Map<String, dynamic> config =
          compileConfig(profile, [_node('a'), _node('b')]);
      final Map<dynamic, dynamic> sel = _byTag(config, '流媒体二跳');
      expect(sel['type'], 'selector');
      final String clone = (sel['outbounds'] as List).first as String;
      expect(_byTag(config, clone)['detour'], '前置');
      final List<dynamic> rules =
          (config['route'] as Map)['rules'] as List<dynamic>;
      expect(
        rules.any((r) => r is Map && r['outbound'] == '流媒体二跳'),
        isTrue,
      );
      final FlowPolicy round = FlowPolicy.fromJson(policy.toJson());
      expect(round.chainPoolId, 'front');
      expect(round.logHits, isFalse);
    });
  });
}
