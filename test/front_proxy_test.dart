// 链式多跳前置：one switch + custom hops, each hop directly
// choosing 经过池 / 指定节点 with a tail own-front switch, shared
// by the rule editor and the node upstream sheet. Model compat
// (legacy chainPoolId / nodeDetours migrate to one hop), compiler
// true multi-hop serialisation （本机 → 跳1 → 跳2 → … → 出口）,
// fail-closed stale hops, node upstream chains, and the editor
// sheets (path diagram, add/delete/reorder, disabled candidates
// with pool mode, collision cleanup, create-pool-as-front,
// manual-failover status sentence instead of a switch).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';
import 'package:skylane/ui/widgets/manual_failover_switch.dart';

ProxyNode _node(
  String id, {
  String? name,
  ProxyProtocol protocol = ProxyProtocol.vless,
  String? password,
}) =>
    ProxyNode(
      id: id,
      name: name ?? id,
      protocol: protocol,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
      password: password,
    );

FlowPolicy _policy({
  List<ChainHop>? chainHops,
  String? chainPoolId,
  String? chainNodeId,
  bool chainFrontNone = false,
  SelectorType selectorType = SelectorType.auto,
  String? selectedNodeId,
}) =>
    FlowPolicy(
      id: 'pol1',
      name: '流媒体',
      flowClass:
          FlowClass(id: 'c1', name: '流媒体', domainSuffixes: ['netflix.com']),
      poolId: 'exit',
      selectorType: selectorType,
      selectedNodeId: selectedNodeId,
      chainHops: chainHops,
      chainPoolId: chainPoolId,
      chainNodeId: chainNodeId,
      chainFrontNone: chainFrontNone,
    );

RoutingProfile _profile(
  FlowPolicy policy, {
  List<ExitPool>? pools,
}) =>
    RoutingProfile(
      id: 'p1',
      name: 'test',
      pools: pools ??
          <ExitPool>[
            ExitPool(id: 'exit', name: '出口', nodeIds: ['a']),
            ExitPool(id: 'front', name: '前置', nodeIds: ['c']),
          ],
      policies: [policy],
      finalPoolId: 'exit',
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

void main() {
  group('model compat', () {
    test('legacy chainPoolId migrates to one pool hop; empty is off', () {
      final FlowPolicy legacyPool = FlowPolicy.fromJson(<String, dynamic>{
        'id': 'p',
        'name': 'n',
        'flowClass': <String, dynamic>{'id': 'c', 'name': 'n'},
        'chainPoolId': 'front',
      });
      expect(legacyPool.chainHops, hasLength(1));
      expect(legacyPool.chainHops.single.mode, ChainFrontMode.pool);
      expect(legacyPool.chainPoolId, 'front');
      final FlowPolicy legacyOff = FlowPolicy.fromJson(<String, dynamic>{
        'id': 'p',
        'name': 'n',
        'flowClass': <String, dynamic>{'id': 'c', 'name': 'n'},
      });
      expect(legacyOff.chainEnabled, isFalse);
      expect(legacyOff.toJson().containsKey('chainHops'), isFalse);
      expect(legacyOff.toJson().containsKey('chainPoolId'), isFalse);
    });

    test('multi-hop round-trip; single hop mirrors legacy keys', () {
      final FlowPolicy multi = _policy(chainHops: const <ChainHop>[
        ChainHop.node('b'),
        ChainHop.pool('front'),
        ChainHop.inherit(),
      ]);
      final Map<String, dynamic> json = multi.toJson();
      expect(json.containsKey('chainPoolId'), isFalse);
      expect(json.containsKey('chainNodeId'), isFalse);
      final FlowPolicy back = FlowPolicy.fromJson(json);
      expect(back.chainHops.map((ChainHop h) => h.encode),
          multi.chainHops.map((ChainHop h) => h.encode));
      expect(back.chainPoolId, isNull);
      final FlowPolicy single = _policy(chainNodeId: 'b');
      expect(single.toJson()['chainNodeId'], 'b');
      expect(FlowPolicy.fromJson(single.toJson()).chainNodeId, 'b');
      final FlowPolicy none = _policy(chainFrontNone: true);
      expect(none.chainAllNone, isTrue);
      expect(FlowPolicy.fromJson(none.toJson()).chainAllNone, isTrue);
    });

    test('copyWith whole chain, legacy replace, clear by mode', () {
      final FlowPolicy multi = _policy(chainHops: const <ChainHop>[
        ChainHop.node('b'),
        ChainHop.pool('front'),
      ]);
      expect(multi.copyWith(chainNodeId: 'x').chainHops.single.nodeId, 'x');
      expect(multi.copyWith(clearChainPoolId: true).chainHops, hasLength(1));
      expect(multi.copyWith(clearChainNodeId: true).chainHops.single.poolId,
          'front');
      expect(multi.copyWith(name: '改名').chainHops, hasLength(2));
      expect(
          multi.copyWith(chainHops: const <ChainHop>[]).chainEnabled, isFalse);
    });

    test('binding multi-hop round-trip; corrupt hops dropped', () {
      final PolicyPoolBinding binding = PolicyPoolBinding(
        poolId: 'exit',
        chainHops: const <ChainHop>[ChainHop.node('b'), ChainHop.pool('f')],
      );
      final PolicyPoolBinding back =
          PolicyPoolBinding.fromJson(binding.toJson());
      expect(back.chainHops.map((ChainHop h) => h.encode),
          binding.chainHops.map((ChainHop h) => h.encode));
      final Map<String, List<ChainHop>> parsed =
          nodeChainHopsFromJson(<String, dynamic>{
        'a': <dynamic>[
          <String, dynamic>{'mode': 'node', 'nodeId': 'b'},
          <String, dynamic>{'mode': 'bogus'},
          <String, dynamic>{'mode': 'pool'},
          'junk',
        ],
        'empty': <dynamic>[],
      });
      expect(parsed['a'], hasLength(1));
      expect(parsed.containsKey('empty'), isFalse);
    });
  });

  group('compiler rule chain', () {
    test('single node hop clones detour via it, overriding own front', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(_policy(chainNodeId: 'b')),
        [_node('a'), _node('b'), _node('c')],
        detourByNodeId: <String, String>{'a': 'c'},
      );
      final Map<dynamic, dynamic> sel = _byTag(config, '流媒体二跳')!;
      final String clone = (sel['outbounds'] as List).first as String;
      expect(_byTag(config, clone)!['detour'], 'b');
      expect(_byTag(config, 'b'), isNotNull);
      expect(_byTag(config, 'a')!['detour'], 'c');
      expect(_routeRejects(config), isFalse);
    });

    test('all-none hop: detour-free clones keep auto urltest', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(_policy(chainFrontNone: true)),
        [_node('a'), _node('c')],
        detourByNodeId: <String, String>{'a': 'c'},
      );
      final Map<dynamic, dynamic> group = _byTag(config, '流媒体出口')!;
      expect(group['type'], 'urltest');
      final String clone = (group['outbounds'] as List).first as String;
      expect(_byTag(config, clone)!.containsKey('detour'), isFalse);
      expect(_byTag(config, 'a')!['detour'], 'c');
    });

    test('chain off: own front applies as before', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(_policy()),
        [_node('a'), _node('c')],
        detourByNodeId: <String, String>{'a': 'c'},
      );
      expect(_byTag(config, '流媒体二跳'), isNull);
      expect(_byTag(config, 'a')!['detour'], 'c');
    });

    test('node → pool serialises 本机→跳1→跳2→出口', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(_policy(chainHops: const <ChainHop>[
          ChainHop.node('b'),
          ChainHop.pool('front'),
        ])),
        [_node('a'), _node('b'), _node('c'), _node('d')],
        detourByNodeId: <String, String>{'a': 'd', 'b': 'd'},
      );
      final Map<dynamic, dynamic> sel = _byTag(config, '流媒体二跳')!;
      final String exitClone = (sel['outbounds'] as List).first as String;
      expect(_byTag(config, exitClone)!['detour'], '流媒体跳2·前置');
      final Map<dynamic, dynamic> stage2 = _byTag(config, '流媒体跳2·前置')!;
      final String memberClone = (stage2['outbounds'] as List).first as String;
      expect(_detourServers(config, memberClone),
          <String>['c.example.com', 'b.example.com', 'd.example.com']);
    });

    test('pool → node serialises in hop order', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(_policy(chainHops: const <ChainHop>[
          ChainHop.pool('front'),
          ChainHop.node('b'),
        ])),
        [_node('a'), _node('b'), _node('c')],
      );
      final Map<dynamic, dynamic> sel = _byTag(config, '流媒体二跳')!;
      final String exitClone = (sel['outbounds'] as List).first as String;
      final String stage2Tag = _byTag(config, exitClone)!['detour'] as String;
      expect(_detourServers(config, stage2Tag), <String>['b.example.com']);
      expect(_byTag(config, stage2Tag)!['detour'], '前置');
    });

    test('trailing inherit hop inserts exit own front before hop1', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(_policy(chainHops: const <ChainHop>[
          ChainHop.node('b'),
          ChainHop.inherit(),
        ])),
        [_node('a'), _node('b'), _node('d')],
        detourByNodeId: <String, String>{'a': 'd'},
      );
      final Map<dynamic, dynamic> sel = _byTag(config, '流媒体二跳')!;
      final String exitClone = (sel['outbounds'] as List).first as String;
      expect(_detourServers(config, exitClone),
          <String>['a.example.com', 'd.example.com', 'b.example.com']);
    });

    test('pool hop keeps its own manual mode and pin', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(
          _policy(chainHops: const <ChainHop>[
            ChainHop.node('b'),
            ChainHop.pool('front'),
          ]),
          pools: <ExitPool>[
            ExitPool(id: 'exit', name: '出口', nodeIds: ['a']),
            ExitPool(
              id: 'front',
              name: '前置',
              nodeIds: ['c', 'e'],
              selectorType: SelectorType.manual,
              selectedNodeId: 'e',
            ),
          ],
        ),
        [_node('a'), _node('b'), _node('c'), _node('e')],
      );
      final Map<dynamic, dynamic> stage2 = _byTag(config, '流媒体跳2·前置')!;
      expect(stage2['type'], 'selector');
      expect(_byTag(config, stage2['default'] as String)!['server'],
          'e.example.com');
    });

    test('stale / duplicate / colliding hops fail closed', () {
      final List<(FlowPolicy, List<ProxyNode>, List<ExitPool>?)> cases =
          <(FlowPolicy, List<ProxyNode>, List<ExitPool>?)>[
        (_policy(chainNodeId: 'gone'), [_node('a')], null),
        (
          _policy(chainNodeId: 'wg'),
          [_node('a'), _node('wg', protocol: ProxyProtocol.wireguard)],
          null
        ),
        (
          _policy(chainPoolId: 'front'),
          [_node('a')],
          <ExitPool>[
            ExitPool(id: 'exit', name: '出口', nodeIds: ['a']),
            ExitPool(id: 'front', name: '前置', nodeIds: const []),
          ]
        ),
        (_policy(chainPoolId: 'exit'), [_node('a'), _node('b')], null),
        (
          _policy(chainHops: const <ChainHop>[
            ChainHop.node('b'),
            ChainHop.node('b'),
          ]),
          [_node('a'), _node('b')],
          null
        ),
        (
          _policy(chainHops: const <ChainHop>[
            ChainHop.pool('front'),
            ChainHop.pool('front'),
          ]),
          [_node('a'), _node('c')],
          null
        ),
      ];
      for (final (
            FlowPolicy policy,
            List<ProxyNode> nodes,
            List<ExitPool>? pools
          ) in cases) {
        final Map<String, dynamic> config =
            compileConfig(_profile(policy, pools: pools), nodes);
        expect(_routeRejects(config), isTrue,
            reason: policy.chainHops.map((ChainHop h) => h.encode).join());
      }
    });

    test('chain exit pool + front hop keeps exit chain order', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(_policy(chainNodeId: 'f'), pools: <ExitPool>[
          ExitPool(
            id: 'exit',
            name: '出口',
            nodeIds: ['a', 'b'],
            chainNodeIds: ['a', 'b'],
          ),
        ]),
        [_node('a'), _node('b'), _node('f')],
      );
      final Map<dynamic, dynamic> sel = _byTag(config, '流媒体二跳')!;
      final String lastClone = sel['default'] as String;
      expect(_detourServers(config, lastClone),
          <String>['b.example.com', 'a.example.com', 'f.example.com']);
    });
  });

  group('compiler node upstream chain', () {
    test('two node hops serialise into the node outbound detour', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(_policy()),
        [_node('a'), _node('b'), _node('c')],
        chainHopsByNodeId: const <String, List<ChainHop>>{
          'a': <ChainHop>[ChainHop.node('b'), ChainHop.node('c')],
        },
      );
      expect(_detourServers(config, 'a'),
          <String>['a.example.com', 'c.example.com', 'b.example.com']);
    });

    test('pool hop and legacy detour both work', () {
      Map<String, dynamic> config = compileConfig(
        _profile(_policy()),
        [_node('a'), _node('c')],
        chainHopsByNodeId: const <String, List<ChainHop>>{
          'a': <ChainHop>[ChainHop.pool('front')],
        },
      );
      expect(_byTag(config, 'a')!['detour'], '前置');
      config = compileConfig(
        _profile(_policy()),
        [_node('a'), _node('c')],
        detourByNodeId: <String, String>{'a': 'c'},
      );
      expect(_byTag(config, 'a')!['detour'], 'c');
    });

    test('mutual upstream chains do not form a detour cycle', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(_policy(), pools: <ExitPool>[
          ExitPool(id: 'exit', name: '出口', nodeIds: ['a', 'b']),
        ]),
        [_node('a'), _node('b')],
        chainHopsByNodeId: const <String, List<ChainHop>>{
          'a': <ChainHop>[ChainHop.node('b')],
          'b': <ChainHop>[ChainHop.node('a')],
        },
      );
      expect(() => jsonEncode(config), returnsNormally);
      for (final Map<dynamic, dynamic> o in _outbounds(config)) {
        expect(o['detour'], isNot(o['tag']));
      }
      expect(_detourServers(config, 'a').length, lessThanOrEqualTo(3));
    });

    test('invalid upstream hop isolates the node with a warning', () {
      final CompileResult result = compileConfigWithWarnings(
        _profile(_policy()),
        [_node('a'), _node('b')],
        chainHopsByNodeId: const <String, List<ChainHop>>{
          'a': <ChainHop>[ChainHop.node('gone'), ChainHop.node('b')],
        },
      );
      // Node a is isolated: it must not dial through b alone
      // (skipping the broken first hop) or bare.
      expect(_byTag(result.config, 'a'), isNull);
      expect(
          result.warnings
              .any((CompileIssue i) => i.code == 'node_front_broken'),
          isTrue);
      expect(
          validateCompileInputs(
            _profile(_policy()),
            [_node('a'), _node('b')],
            chainHopsByNodeId: const <String, List<ChainHop>>{
              'a': <ChainHop>[ChainHop.node('gone'), ChainHop.node('b')],
            },
          ).any((CompileIssue i) => i.code == 'node_chain_node_missing'),
          isTrue);
    });
  });

  group('data layer', () {
    test('StoredState nodeChainHops round-trip; old doc readable', () {
      final StoredState state = StoredState(
        nodeChainHops: const <String, List<ChainHop>>{
          'a': <ChainHop>[ChainHop.node('b'), ChainHop.pool('front')],
        },
      );
      final StoredState back = StoredState.fromJson(state.toJson());
      expect(back.nodeChainHops['a']!.map((ChainHop h) => h.encode),
          <String>['node::b', 'pool:front:']);
      final StoredState old = StoredState.fromJson(<String, dynamic>{
        'nodeDetours': {'a': 'b'}
      });
      expect(old.nodeChainHops, isEmpty);
      expect(old.nodeDetours, <String, String>{'a': 'b'});
    });

    test('setNodeChainHops mirror / inherit-keep / clear semantics', () {
      final AppController app = AppController();
      app.setNodeChainHops('a', const <ChainHop>[ChainHop.node('b')]);
      expect(app.state.nodeDetours['a'], 'b');
      app.setNodeChainHops('a', const <ChainHop>[
        ChainHop.node('b'),
        ChainHop.inherit(),
      ]);
      expect(app.state.nodeDetours['a'], 'b');
      app.setNodeChainHops('a', const <ChainHop>[
        ChainHop.node('b'),
        ChainHop.node('c'),
      ]);
      expect(app.state.nodeDetours.containsKey('a'), isFalse);
      expect(app.nodeChainHopsOf('a'), hasLength(2));
      app.setNodeChainHops('a', const <ChainHop>[]);
      expect(app.state.nodeChainHops.containsKey('a'), isFalse);
      expect(app.nodeChainHopsOf('a'), isEmpty);
      app.setNodeDetour('a', 'c');
      expect(app.nodeChainHopsOf('a').single.nodeId, 'c');
    });
  });

  group('rule editor chain section', () {
    ProxyNode uiNode(String id, String name) => ProxyNode(
          id: id,
          name: name,
          protocol: ProxyProtocol.shadowsocks,
          server: '$id.example.com',
          port: 8388,
          password: 'pw',
          method: 'aes-256-gcm',
          region: 'HK',
        );

    Future<EngineController> pumpEditor(
      WidgetTester tester, {
      required List<ExitPool> pools,
      required FlowPolicy policy,
      Map<String, String> detours = const <String, String>{},
    }) async {
      final AppController app = AppController();
      app.state.manualNodes.addAll(<ProxyNode>[
        uiNode('a', 'A节点'),
        uiNode('b', 'B节点'),
        uiNode('c', 'C节点'),
      ]);
      app.state.nodeDetours.addAll(detours);
      final EngineController engine = EngineController(app: app);
      engine.applyProfile(RoutingProfile(
        id: 'p1',
        name: 'test',
        pools: pools,
        policies: [policy],
        finalPoolId: 'exit',
      ));
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: StrategyPage(engine: engine, controller: app),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      for (int i = 0; i < 8 && find.text('搜索规则').evaluate().isEmpty; i++) {
        await tester.drag(find.byType(ListView).first, const Offset(0, -600));
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.enterText(find.byType(TextField).first, '流媒体');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.ensureVisible(find.text('流媒体').last);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('流媒体').last);
      await tester.pump(const Duration(milliseconds: 400));
      final Finder ruleActions = find.byWidgetPredicate((Widget w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('policy-edit-'));
      await tester.ensureVisible(ruleActions.last);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(ruleActions.last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('规则详情'), findsOneWidget);
      await tester.ensureVisible(find.text('链式代理（多跳）'));
      await tester.pump(const Duration(milliseconds: 300));
      return engine;
    }

    FlowPolicy uiPolicy({
      List<ChainHop>? chainHops,
      String? chainPoolId,
      SelectorType selectorType = SelectorType.auto,
      String? selectedNodeId,
    }) =>
        FlowPolicy(
          id: 'pol1',
          name: '流媒体',
          flowClass:
              FlowClass(id: 'c1', name: '流媒体', domainSuffixes: ['netflix.com']),
          poolId: 'exit',
          selectorType: selectorType,
          selectedNodeId: selectedNodeId,
          chainHops: chainHops,
          chainPoolId: chainPoolId,
        );

    testWidgets('off shows self front; switch on, add/reorder/delete, save',
        (WidgetTester tester) async {
      final EngineController engine = await pumpEditor(
        tester,
        pools: <ExitPool>[
          ExitPool(id: 'exit', name: '出口池', nodeIds: ['a']),
          ExitPool(id: 'front', name: '前置池', nodeIds: ['b']),
        ],
        policy: uiPolicy(),
        detours: const <String, String>{'a': 'c'},
      );
      expect(find.byKey(const ValueKey<String>('front-path-diagram')),
          findsOneWidget);
      expect(find.text('前置（经「C节点」中转·自带）'), findsOneWidget);
      expect(find.textContaining('出口走向：'), findsNothing);
      // v2: the rule exits through its own dedicated pool
      // （名=规则名）, cloned from the 出口池 template — the
      // diagram names the dedicated pool, not the template.
      expect(find.text('出口（流媒体）'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('chain-hops-switch')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('第 1 跳'), findsOneWidget);
      for (final String label in <String>['经过池', '指定节点']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      for (final String label in <String>['不用', '跟随节点自带', '指定前置']) {
        expect(find.text(label), findsNothing, reason: label);
      }
      expect(find.byKey(const ValueKey<String>('chain-hop-kind-pool-0')),
          findsOneWidget);
      expect(find.byKey(const ValueKey<String>('chain-hop-kind-node-0')),
          findsOneWidget);
      expect(find.text('带上出口自带前置'), findsOneWidget);
      expect(find.textContaining('关：不带出口自带前置（C节点）'), findsOneWidget);

      await tester
          .ensureVisible(find.byKey(const ValueKey<String>('chain-hop-add')));
      await tester.tap(find.byKey(const ValueKey<String>('chain-hop-add')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('第 2 跳'), findsOneWidget);
      await tester.ensureVisible(
          find.byKey(const ValueKey<String>('chain-hop-more-1')));
      await tester.tap(find.byKey(const ValueKey<String>('chain-hop-more-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('chain-hop-up-1')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('第1跳 · '), findsWidgets);
      await tester.ensureVisible(
          find.byKey(const ValueKey<String>('chain-hop-more-0')));
      await tester.tap(find.byKey(const ValueKey<String>('chain-hop-more-0')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey<String>('chain-hop-delete-0')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('第 2 跳'), findsNothing);

      await tester.ensureVisible(find.text('保存'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('保存'));
      await tester.pump(const Duration(milliseconds: 600));
      final FlowPolicy saved = engine.profile.policies.single;
      expect(saved.chainHops, hasLength(1));
      expect(saved.chainHops.single.mode, ChainFrontMode.pool);
      // Default preselection must skip the exit's clone-source
      // template （出口池） and land on the real front pool.
      expect(saved.chainPoolId, 'front');
      // Saving the chain edits the dedicated pool in place:
      // still exactly the two templates + the dedicated pool,
      // bound to the rule, template untouched.
      expect(engine.profile.pools, hasLength(3));
      expect(saved.poolId, isNot('exit'));
      expect(engine.profile.poolById(saved.poolId)?.name, '流媒体');
      expect(engine.profile.poolById('exit')?.nodeIds, <String>['a']);
      // 滚动卡：属性行与中区滚动屏出口行都说中转去向，
      // 同一事实出现不止一处；保存后卡上能看到即可。
      expect(find.textContaining('经「前置池」池中转'), findsWidgets);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('no usable front pool: create one and it is selected',
        (WidgetTester tester) async {
      // v2: the exit's clone-source template is a distinct
      // pool that can front, so a truly front-less fixture
      // needs every non-exit pool empty (the dedicated exit
      // pool itself is blocked as 当前出口池）.
      final EngineController engine = await pumpEditor(
        tester,
        pools: <ExitPool>[
          ExitPool(id: 'exit', name: '出口池', nodeIds: const []),
          ExitPool(id: 'empty', name: '空池', nodeIds: const []),
        ],
        policy: uiPolicy(),
      );
      await tester.tap(find.byKey(const ValueKey<String>('chain-hops-switch')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.ensureVisible(
          find.byKey(const ValueKey<String>('chain-hop-kind-pool-0')));
      await tester
          .tap(find.byKey(const ValueKey<String>('chain-hop-kind-pool-0')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('现在没有可选的池'), findsOneWidget);
      await tester.ensureVisible(
          find.byKey(const ValueKey<String>('front-create-pool-0')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester
          .tap(find.byKey(const ValueKey<String>('front-create-pool-0')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('新建出口池'), findsWidgets);
      final Finder nodeRow =
          find.byKey(const ValueKey<String>('node-template-check-b'));
      for (int i = 0; i < 10 && nodeRow.evaluate().isEmpty; i++) {
        await tester.drag(
            find.byKey(const ValueKey<String>('node-template-list')),
            const Offset(0, -400));
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.ensureVisible(nodeRow.last);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(nodeRow.last);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('保存').last);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.textContaining('已新建池「前置池」并选上'), findsOneWidget);
      await tester.ensureVisible(find.text('保存').last);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('保存').last);
      await tester.pump(const Duration(milliseconds: 600));
      final FlowPolicy saved = engine.profile.policies.single;
      expect(saved.chainHops.single.mode, ChainFrontMode.pool);
      expect(engine.profile.poolById(saved.chainPoolId)?.name, '前置池');
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('pool list shows exit/mode/members + disabled reasons',
        (WidgetTester tester) async {
      await pumpEditor(
        tester,
        pools: <ExitPool>[
          ExitPool(id: 'exit', name: '出口池', nodeIds: ['a']),
          ExitPool(id: 'front', name: '前置池', nodeIds: ['b']),
          ExitPool(id: 'empty', name: '空池', nodeIds: const []),
          ExitPool(
            id: 'reject',
            name: '拦截池',
            nodeIds: ['b'],
            includeReject: true,
            selectorType: SelectorType.manual,
            selectedNodeId: kRejectMemberId,
          ),
        ],
        policy: uiPolicy(chainPoolId: 'front'),
      );
      // Pool picker collapses to current + 更换; expanded rows
      // state current exit / mode / member count and blocked
      // pools stay visible, disabled, with the reason.
      await tester.ensureVisible(
          find.byKey(const ValueKey<String>('chain-hop-pick-pool-0')));
      await tester
          .tap(find.byKey(const ValueKey<String>('chain-hop-pick-pool-0')));
      await tester.pump(const Duration(milliseconds: 300));
      final Finder frontRow =
          find.byKey(const ValueKey<String>('chain-hop-pool-option-0-front'));
      await tester.ensureVisible(frontRow);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('当前选中：自动挑选（运行时决定） · 模式：自动 · 成员 1 个节点'),
          findsWidgets);
      expect(find.textContaining('成员 0 个节点 · 无可用节点，不能当前置'), findsOneWidget);
      expect(
          find.textContaining(
              '当前选中：拦截 · 模式：手动 · 成员 1 个节点 · 当前固定为拦截（REJECT），不能当前置'),
          findsOneWidget);
      expect(find.text('当前池'), findsOneWidget);
      await tester.tap(frontRow);
      await tester.pump(const Duration(milliseconds: 400));

      await tester.ensureVisible(find.text('共用出口'));
      await tester.tap(find.text('共用出口'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.ensureVisible(find.text('选共用出口'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find
          .descendant(
            of: find.ancestor(
                of: find.text('选共用出口'), matching: find.byType(Column)),
            matching: find.byType(DropdownButtonFormField<String>),
          )
          .first);
      await tester.pump(const Duration(milliseconds: 500));
      // Pick the front pool itself as the shared exit: collision
      // is retained with a notice, never auto-reselected.
      final Finder frontAsExit = find.byWidgetPredicate((Widget w) =>
          w is Text &&
          (w.data ?? '').contains('前置池 · ') &&
          (w.data ?? '').contains('条规则在用'));
      await tester.ensureVisible(frontAsExit.last);
      await tester.tap(frontAsExit.last);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('没有自动改选'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets(
        'manual section: status sentence, global switch only in settings',
        (WidgetTester tester) async {
      await pumpEditor(
        tester,
        pools: <ExitPool>[
          ExitPool(id: 'exit', name: '出口池', nodeIds: ['a']),
        ],
        policy: uiPolicy(
          selectorType: SelectorType.manual,
          selectedNodeId: 'a',
        ),
      );
      // 开关只留设置页；故障切换状态并入手动模式说明一句。
      expect(find.byType(ManualFailoverSwitchRow), findsNothing);
      expect(
        find.textContaining('确认故障才换同池可用节点（故障切换已开启）'),
        findsWidgets,
      );
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('node upstream sheet', () {
    testWidgets('legacy detour opens as one hop; add second hop and save',
        (WidgetTester tester) async {
      ProxyNode uiNode(String id, String name) => ProxyNode(
            id: id,
            name: name,
            protocol: ProxyProtocol.shadowsocks,
            server: '$id.example.com',
            port: 8388,
            password: 'pw',
            method: 'aes-256-gcm',
            region: 'HK',
          );
      final AppController app = AppController();
      app.state.manualNodes.addAll(<ProxyNode>[
        uiNode('a', 'A节点'),
        uiNode('b', 'B节点'),
        uiNode('c', 'C节点'),
      ]);
      app.state.nodeDetours['a'] = 'c';
      final EngineController engine = EngineController(app: app);
      engine.applyProfile(RoutingProfile(
        id: 'p1',
        name: 'test',
        pools: <ExitPool>[
          ExitPool(id: 'exit', name: '出口池', nodeIds: ['a', 'b', 'c']),
        ],
        policies: const <FlowPolicy>[],
        finalPoolId: 'exit',
      ));
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SubscriptionsPage(
              controller: app,
              engine: engine,
              askImportScope: true,
              onAskImportScopeChanged: (_) {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.textContaining('全部 ·').first);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.longPress(find.text('A节点').first);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('更换上游'), findsOneWidget);
      expect(find.textContaining('经 C节点 中转'), findsWidgets);
      await tester.tap(find.text('更换上游'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('链式代理（多跳）'), findsOneWidget);
      expect(find.textContaining('第 1 跳 · 指定节点「C节点」'), findsOneWidget);
      final Finder addHop = find.byKey(const ValueKey<String>('chain-hop-add'));
      await tester.scrollUntilVisible(addHop, 200,
          scrollable: find.byType(Scrollable).last);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tapAt(tester.getCenter(addHop));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('第 2 跳'), findsOneWidget);
      await tester.ensureVisible(find.text('保存'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('保存'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(app.state.nodeChainHops['a'], hasLength(2));
      expect(app.state.nodeChainHops['a']!.first.nodeId, 'c');
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
