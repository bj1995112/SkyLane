// Proxy-chain pool on the new ChainHop model: legacy
// chainNodeIds migrate to node hops, saving writes chainHops,
// pool hops compile as stages in dial order (last hop exits),
// duplicates / self-reference fail closed, and the editor's
// last-hop-is-exit shape has no on/off or tail switch.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/ui/widgets/chain_hops_editor.dart';

ProxyNode _node(String id) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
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

void main() {
  group('legacy migration', () {
    test('chainNodeIds JSON opens as node hops, saves chainHops', () {
      final ExitPool pool = ExitPool.fromJson(<String, dynamic>{
        'id': 'chain-1',
        'name': '旧链',
        'nodeIds': <String>['a', 'b'],
        'chainNodeIds': <String>['a', 'b'],
        'selectorType': 'manual',
        'selectedNodeId': 'b',
      });
      expect(pool.isChain, isTrue);
      expect(pool.chainHops,
          <ChainHop>[const ChainHop.node('a'), const ChainHop.node('b')]);
      expect(pool.chainNodeIds, <String>['a', 'b']);
      final Map<String, dynamic> json = pool.toJson();
      expect(json.containsKey('chainNodeIds'), isFalse);
      expect(json['chainHops'], <Map<String, dynamic>>[
        <String, dynamic>{'mode': 'node', 'nodeId': 'a'},
        <String, dynamic>{'mode': 'node', 'nodeId': 'b'},
      ]);
      final ExitPool back = ExitPool.fromJson(json);
      expect(back.chainHops, pool.chainHops);
    });

    test('pool hops round-trip; copyWith preserves them', () {
      final ExitPool pool = ExitPool(
        id: 'chain-1',
        name: '新链',
        chainHops: const <ChainHop>[ChainHop.pool('front'), ChainHop.node('b')],
      );
      final ExitPool back = ExitPool.fromJson(pool.toJson());
      expect(back.chainHops, pool.chainHops);
      expect(back.chainNodeIds, <String>['b']);
      expect(back.chainHopPoolIds, <String>['front']);
      expect(pool.copyWith(name: '改名').chainHops, pool.chainHops);
      expect(pool.copyWithIdentity(id: 'chain-2').chainHops, pool.chainHops);
    });
  });

  group('pool-hop chain compilation', () {
    final ExitPool front = ExitPool(
      id: 'front',
      name: '前置池',
      nodeIds: <String>['a'],
      selectorType: SelectorType.manual,
      selectedNodeId: 'a',
    );

    test('pool hop then node hop: last hop exits, dial order kept', () {
      final ExitPool chain = ExitPool(
        id: 'chain-1',
        name: '链池',
        nodeIds: <String>['b'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'b',
        chainHops: const <ChainHop>[ChainHop.pool('front'), ChainHop.node('b')],
      );
      final RoutingProfile profile = RoutingProfile(
        id: 'p1',
        name: 'test',
        pools: <ExitPool>[front, chain],
        finalPoolId: chain.id,
      );
      final Map<String, dynamic> config =
          compileConfig(profile, <ProxyNode>[_node('a'), _node('b')]);
      final Map<dynamic, dynamic> poolOut = _byTag(config, '链池')!;
      expect(poolOut['type'], 'selector');
      final String exitTag = poolOut['default'] as String;
      // Exit stage is node b dialing through the front pool group.
      expect(_byTag(config, exitTag)!['server'], 'b.example.com');
      expect(_byTag(config, exitTag)!['detour'], '前置池');
    });

    test('node hop then pool hop: pool group is the exit stage', () {
      final ExitPool chain = ExitPool(
        id: 'chain-1',
        name: '链池',
        nodeIds: <String>['b'],
        selectorType: SelectorType.manual,
        chainHops: const <ChainHop>[ChainHop.node('b'), ChainHop.pool('front')],
      );
      final RoutingProfile profile = RoutingProfile(
        id: 'p1',
        name: 'test',
        pools: <ExitPool>[front, chain],
        finalPoolId: chain.id,
      );
      final Map<String, dynamic> config =
          compileConfig(profile, <ProxyNode>[_node('a'), _node('b')]);
      final Map<dynamic, dynamic> poolOut = _byTag(config, '链池')!;
      final String exitTag = poolOut['default'] as String;
      // Exit stage is a clone group of the front pool members
      // dialing through node b.
      final Map<dynamic, dynamic> group = _byTag(config, exitTag)!;
      expect(group['type'], 'selector');
      final String memberTag =
          (group['outbounds'] as List<dynamic>).single as String;
      expect(_byTag(config, memberTag)!['server'], 'a.example.com');
      expect(_byTag(config, memberTag)!['detour'], 'b');
    });

    test('duplicate / self pool hop fails closed, never skips', () {
      for (final List<ChainHop> hops in <List<ChainHop>>[
        const <ChainHop>[ChainHop.pool('front'), ChainHop.pool('front')],
        const <ChainHop>[ChainHop.pool('chain-1'), ChainHop.node('b')],
        const <ChainHop>[ChainHop.pool('missing'), ChainHop.node('b')],
      ]) {
        final ExitPool chain = ExitPool(
          id: 'chain-1',
          name: '链池',
          selectorType: SelectorType.manual,
          chainHops: hops,
        );
        final RoutingProfile profile = RoutingProfile(
          id: 'p1',
          name: 'test',
          pools: <ExitPool>[front, chain],
          finalPoolId: chain.id,
        );
        final Map<String, dynamic> config =
            compileConfig(profile, <ProxyNode>[_node('a'), _node('b')]);
        expect(_byTag(config, '链池'), isNull, reason: '$hops');
      }
    });
  });

  testWidgets('last-hop-is-exit editor: no switches, path ends at target',
      (WidgetTester tester) async {
    final List<ProxyNode> nodes = <ProxyNode>[_node('a'), _node('b')];
    final List<ExitPool> pools = <ExitPool>[
      ExitPool(
        id: 'front',
        name: '前置池',
        nodeIds: <String>['a'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'a',
      ),
    ];
    List<ChainHop> hops = const <ChainHop>[
      ChainHop.pool('front'),
      ChainHop.node('b'),
    ];
    tester.view.physicalSize = const Size(390, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              return SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ChainHopsEditor(
                  enabled: true,
                  onEnabledChanged: (_) {},
                  lastHopIsExit: true,
                  hops: hops,
                  onHopsChanged: (List<ChainHop> next) =>
                      setState(() => hops = next),
                  pools: pools,
                  membersOf: (ExitPool pool) => <ProxyNode>[
                    for (final String id in pool.nodeIds)
                      nodes.firstWhere((ProxyNode n) => n.id == id),
                  ],
                  nodes: nodes,
                  exitLabel: '代理链',
                  exitPoolId: 'chain-1',
                  selfFrontNames: const <String>[],
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(
        find.byKey(const ValueKey<String>('chain-hops-switch')), findsNothing);
    expect(find.byKey(const ValueKey<String>('chain-tail-inherit-switch')),
        findsNothing);
    expect(find.textContaining('最后一跳为出口'), findsWidgets);
    expect(find.text('目标'), findsOneWidget);
    expect(find.textContaining('出口（代理链）'), findsNothing);
    expect(find.text('经过池'), findsWidgets);
    expect(find.text('指定节点'), findsWidgets);
    expect(find.byKey(const ValueKey<String>('chain-hop-add')), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('chain-test-all')), findsOneWidget);
  });
}
