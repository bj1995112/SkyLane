/// 全部节点删节点 A+B: subscription nodes go on the 已删除名单
/// (restorable, legacy hidden included), manual nodes are truly
/// deleted, references are cleaned uniformly, and one delete can
/// be undone whole via its snapshot.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';

import 'temp_dir_cleanup.dart';

ProxyNode _node(String id, String name, {String? subscriptionId}) =>
    ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.trojan,
      server: '$id.example.com',
      port: 443,
      password: 'secret',
      region: 'HK',
      subscriptionId: subscriptionId,
    );

List<String> _ids(List<ProxyNode> nodes) =>
    nodes.map((ProxyNode n) => n.id).toList();

ExitPool _poolOf(AppController c, String id) =>
    c.state.activeProfile!.pools.firstWhere((ExitPool p) => p.id == id);

FlowPolicy _policyOf(AppController c, String id) =>
    c.state.activeProfile!.policies.firstWhere((FlowPolicy p) => p.id == id);

/// Minimal profile wired so m1 （手动） and s1 （订阅） are referenced
/// from every place deletion must clean: pool members, pool pin,
/// pool front chain, rule pin, rule chain, node upstream chain,
/// favourites, latency and the global selection. k1 is the keeper
/// node every list should retain; s2 is an untouched subscription
/// node.
Future<AppController> _fixture(
  Directory dir, {
  bool withChainPool = false,
  Map<String, NodeOverride> extraOverrides = const <String, NodeOverride>{},
}) async {
  final AppController c = AppController(store: AppStore(directory: dir));
  await c.load();
  c.replaceState(StoredState(
    subscriptions: <Subscription>[
      Subscription(
        id: 'sub1',
        name: '机场',
        url: 'https://example.com/sub',
        nodes: <ProxyNode>[
          _node('s1', '订阅节点一', subscriptionId: 'sub1'),
          _node('s2', '订阅节点二', subscriptionId: 'sub1'),
        ],
      ),
    ],
    manualNodes: <ProxyNode>[
      _node('m1', '手动节点'),
      _node('k1', '保留节点'),
    ],
    favoriteNodeIds: <String>['m1', 'k1'],
    poolFavoriteNodeIds: <String, List<String>>{
      'pool-main': <String>['m1', 's1', 'k1'],
    },
    groupSelections: <String, String>{'group-1': 'm1'},
    nodeDetours: <String, String>{'k1': 'm1'},
    nodeChainHops: <String, List<ChainHop>>{
      'k1': <ChainHop>[ChainHop.node('m1'), ChainHop.node('s1')],
      'm1': <ChainHop>[ChainHop.node('k1')],
    },
    nodeLatencies: <String, NodeLatency>{
      'm1': NodeLatency(latencyMs: 11),
      's1': NodeLatency(latencyMs: 22),
      'k1': NodeLatency(latencyMs: 33),
    },
    nodeOverrides: <String, NodeOverride>{
      's1': const NodeOverride(alias: '港订'),
      'm1': const NodeOverride(alias: '手动别名'),
      ...extraOverrides,
    },
    settings: AppSettings(selectedNodeId: 'm1'),
  ));
  c.setActiveProfile(RoutingProfile(
    id: 'profile-1',
    name: '测试方案',
    finalPoolId: 'pool-main',
    pools: <ExitPool>[
      ExitPool(
        id: 'pool-main',
        name: '主池',
        nodeIds: <String>['m1', 's1', 'k1'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'm1',
        frontChainHops: const <ChainHop>[
          ChainHop.node('m1'),
          ChainHop.none(),
        ],
      ),
      ExitPool(
        id: 'pool-front',
        name: '前置池',
        nodeIds: <String>['k1'],
        frontChainHops: const <ChainHop>[ChainHop.node('s1')],
      ),
      if (withChainPool)
        ExitPool(
          id: 'pool-chain',
          name: '链池',
          nodeIds: <String>['k1', 'm1'],
          chainNodeIds: <String>['k1', 'm1'],
        ),
    ],
    policies: <FlowPolicy>[
      FlowPolicy(
        id: 'rule-pin',
        name: '规则指定',
        flowClass: FlowClass(id: 'fc-pin', name: '指定类'),
        poolId: 'pool-main',
        selectorType: SelectorType.manual,
        selectedNodeId: 'm1',
        chainHops: const <ChainHop>[
          ChainHop.node('m1'),
          ChainHop.node('k1'),
        ],
      ),
      FlowPolicy(
        id: 'rule-sub',
        name: '订阅规则',
        flowClass: FlowClass(id: 'fc-sub', name: '订阅类'),
        poolId: 'pool-front',
        selectorType: SelectorType.manual,
        selectedNodeId: 's1',
      ),
    ],
  ));
  return c;
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skylane-node-del-');
  });

  tearDown(() async {
    await dir.deleteTemp();
  });

  group('NodeOverride deleted JSON', () {
    test('deleted round-trips and is not written as hidden', () {
      const NodeOverride overlay =
          NodeOverride(alias: '港订', region: 'HK', deleted: true);
      final Map<String, dynamic> json = overlay.toJson();
      expect(json['deleted'], isTrue);
      expect(json.containsKey('hidden'), isFalse);

      final NodeOverride back = NodeOverride.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      );
      expect(back.deleted, isTrue);
      expect(back.hidden, isFalse);
      expect(back.isDeleted, isTrue);
      expect(back.alias, '港订');
      expect(back.region, 'HK');
      expect(back.isEmpty, isFalse);
    });

    test('legacy hidden JSON reads as deleted; empty writes neither', () {
      final NodeOverride legacy =
          NodeOverride.fromJson(<String, dynamic>{'hidden': true});
      expect(legacy.isDeleted, isTrue);
      expect(legacy.isEmpty, isFalse);

      const NodeOverride empty = NodeOverride();
      expect(empty.deleted, isFalse);
      expect(empty.isDeleted, isFalse);
      expect(empty.toJson().containsKey('deleted'), isFalse);
      expect(empty.toJson().containsKey('hidden'), isFalse);
      expect(
        NodeOverride.fromJson(<String, dynamic>{}).isDeleted,
        isFalse,
      );
    });
  });

  group('subscription node deletion （已删除名单）', () {
    test('leaves visibleNodes, enters deletedNodes, restores back',
        () async {
      final AppController c = await _fixture(dir);
      expect(_ids(c.visibleNodes), containsAll(<String>['s1', 's2', 'm1']));
      expect(c.deletedNodes, isEmpty);
      expect(c.isNodeDeleted('s1'), isFalse);

      final NodeDeletionResult result = c.deleteNodes(<String>{'s1'});
      expect(result.impact.nodeIds, <String>{'s1'});
      expect(result.impact.manualCount, 0);
      expect(result.impact.subscriptionCount, 1);

      // On the list, not truly deleted: the subscription still
      // carries the node so it can come back.
      expect(_ids(c.visibleNodes), isNot(contains('s1')));
      expect(_ids(c.deletedNodes), <String>['s1']);
      expect(c.deletedNodes.single.name, '港订'); // alias overlay kept
      expect(c.isNodeDeleted('s1'), isTrue);
      expect(
        c.subscriptions.single.nodes.map((ProxyNode n) => n.id),
        contains('s1'),
      );
      expect(c.nodeOverrideOf('s1')?.deleted, isTrue);
      expect(c.nodeOverrideOf('s1')?.alias, '港订');

      // References to it are cleaned the same way as a manual node.
      expect(_poolOf(c, 'pool-main').nodeIds, <String>['m1', 'k1']);
      expect(_poolOf(c, 'pool-front').frontChainHops, isEmpty);
      expect(_policyOf(c, 'rule-sub').selectedNodeId, isNull);
      expect(c.state.nodeChainHops['k1'], <ChainHop>[ChainHop.node('m1')]);
      expect(c.isPoolFavoriteNode('pool-main', 's1'), isFalse);
      expect(c.latencyOf('s1'), isNull);

      // The list survives a reload (overlay beside subscription).
      await c.flushSaves();
      final AppController c2 = AppController(store: AppStore(directory: dir));
      await c2.load();
      expect(_ids(c2.visibleNodes), isNot(contains('s1')));
      expect(_ids(c2.deletedNodes), <String>['s1']);
      expect(c2.isNodeDeleted('s1'), isTrue);

      c2.restoreDeletedNode('s1');
      expect(_ids(c2.visibleNodes), contains('s1'));
      expect(
        c2.visibleNodes.firstWhere((ProxyNode n) => n.id == 's1').name,
        '港订',
      );
      expect(c2.deletedNodes, isEmpty);
      expect(c2.isNodeDeleted('s1'), isFalse);
      expect(c2.nodeOverrideOf('s1')?.deleted, isNot(isTrue));
      // Restoring from the list does not revive cleaned pool
      // membership; only undoing the delete does that.
      expect(_poolOf(c2, 'pool-main').nodeIds, isNot(contains('s1')));
    });

    test('legacy hidden node counts as deleted and can be restored',
        () async {
      final AppController c = await _fixture(
        dir,
        extraOverrides: <String, NodeOverride>{
          's2': const NodeOverride(hidden: true),
        },
      );
      expect(_ids(c.visibleNodes), isNot(contains('s2')));
      expect(_ids(c.deletedNodes), <String>['s2']);
      expect(c.isNodeDeleted('s2'), isTrue);
      expect(c.isNodeHidden('s2'), isTrue);

      c.restoreDeletedNode('s2');
      expect(_ids(c.visibleNodes), contains('s2'));
      expect(c.deletedNodes, isEmpty);
      expect(c.isNodeDeleted('s2'), isFalse);
      // Nothing else was in the overlay, so it is gone entirely.
      expect(c.nodeOverrideOf('s2'), isNull);
    });
  });

  group('manual node deletion （真删 + 引用清理）', () {
    test('node and every reference to it are removed', () async {
      final AppController c = await _fixture(dir, withChainPool: true);
      expect(_ids(c.manualNodes), <String>['m1', 'k1']);

      final NodeDeletionResult result = c.deleteNodes(<String>{'m1'});
      expect(result.impact.manualCount, 1);
      expect(result.impact.subscriptionCount, 0);

      // Truly gone: not in manual nodes, not parked on the list,
      // its overlay goes with it.
      expect(_ids(c.manualNodes), <String>['k1']);
      expect(_ids(c.visibleNodes), isNot(contains('m1')));
      expect(_ids(c.deletedNodes), isNot(contains('m1')));
      expect(c.nodeOverrideOf('m1'), isNull);

      // Pool member / pin / front-chain hop.
      final ExitPool main = _poolOf(c, 'pool-main');
      expect(main.nodeIds, <String>['s1', 'k1']);
      expect(main.selectedNodeId, isNull);
      expect(main.frontChainHops, const <ChainHop>[ChainHop.none()]);

      // Chain pool hop (and its mirrored member entry).
      final ExitPool chain = _poolOf(c, 'pool-chain');
      expect(chain.chainNodeIds, <String>['k1']);
      expect(chain.nodeIds, <String>['k1']);

      // Rule pin + rule chain hop; the keeper hop stays.
      final FlowPolicy rule = _policyOf(c, 'rule-pin');
      expect(rule.selectedNodeId, isNull);
      expect(rule.chainHops, <ChainHop>[ChainHop.node('k1')]);

      // Node upstream chain: hop pointing at m1 drops, m1's own
      // chain entry goes with the node.
      expect(c.state.nodeChainHops['k1'], <ChainHop>[ChainHop.node('s1')]);
      expect(c.state.nodeChainHops.containsKey('m1'), isFalse);
      expect(c.state.nodeDetours.containsKey('k1'), isFalse);

      // Favourites / latency / selections.
      expect(c.isFavoriteNode('m1'), isFalse);
      expect(c.isFavoriteNode('k1'), isTrue);
      expect(c.isPoolFavoriteNode('pool-main', 'm1'), isFalse);
      expect(c.isPoolFavoriteNode('pool-main', 'k1'), isTrue);
      expect(c.latencyOf('m1'), isNull);
      expect(c.latencyOf('k1')?.latencyMs, 33);
      expect(c.settings.selectedNodeId, isNull);
      expect(c.state.groupSelections.containsKey('group-1'), isFalse);

      // Untouched nodes stay put.
      expect(_ids(c.visibleNodes), containsAll(<String>['s1', 's2', 'k1']));
      expect(_poolOf(c, 'pool-front').frontChainHops,
          const <ChainHop>[ChainHop.node('s1')]);
    });
  });

  group('nodeDeletionImpact', () {
    test('counts and names every reference, mutates nothing', () async {
      final AppController c = await _fixture(dir);

      final NodeDeletionImpact impact =
          c.nodeDeletionImpact(<String>{'m1', 's1', 'missing'});
      expect(impact.nodeIds, <String>{'m1', 's1'});
      expect(impact.manualCount, 1);
      expect(impact.subscriptionCount, 1);
      // Pools listing either node as a member （前置池 only fronts
      // through s1, so it is a chain description, not a member).
      expect(impact.poolNames, <String>['主池']);
      // 主池 is pinned to m1; m1 is also the global selection.
      expect(impact.currentPoolNames, contains('主池'));
      expect(impact.currentPoolNames, contains('全局当前选中'));
      expect(impact.ruleNames, <String>['规则指定', '订阅规则']);
      // 主池 front hop, 前置池 front hop, 规则指定 chain hop,
      // 保留节点 upstream hops (m1 + s1).
      expect(impact.chainDescriptions, hasLength(4));
      final String chains = impact.chainDescriptions.join('\n');
      expect(chains, contains('主池'));
      expect(chains, contains('前置池'));
      expect(chains, contains('规则指定'));
      expect(chains, contains('保留节点'));
      // 主池 members 2 + pin 1 + front 1, 前置池 front 1,
      // rules pin/hop 2 + pin 1, upstream 2, global selection 1.
      expect(impact.referenceCount, 11);

      // Asking must not delete anything.
      expect(_ids(c.manualNodes), contains('m1'));
      expect(_ids(c.visibleNodes), containsAll(<String>['m1', 's1']));
      expect(c.isNodeDeleted('s1'), isFalse);
      expect(_poolOf(c, 'pool-main').nodeIds, <String>['m1', 's1', 'k1']);
    });

    test('unknown ids impact nothing and delete as a no-op', () async {
      final AppController c = await _fixture(dir);
      final NodeDeletionImpact impact =
          c.nodeDeletionImpact(<String>{'missing'});
      expect(impact.nodeIds, isEmpty);
      expect(impact.manualCount, 0);
      expect(impact.subscriptionCount, 0);
      expect(impact.poolNames, isEmpty);
      expect(impact.currentPoolNames, isEmpty);
      expect(impact.ruleNames, isEmpty);
      expect(impact.chainDescriptions, isEmpty);
      expect(impact.referenceCount, 0);

      final NodeDeletionResult result = c.deleteNodes(<String>{'missing'});
      expect(result.impact.nodeIds, isEmpty);
      expect(_ids(c.visibleNodes),
          containsAll(<String>['s1', 's2', 'm1', 'k1']));
    });
  });

  group('restoreNodeDeletion （撤销）', () {
    test('mixed manual + subscription delete restores whole', () async {
      final AppController c = await _fixture(dir, withChainPool: true);

      final NodeDeletionResult result =
          c.deleteNodes(<String>{'m1', 's1'});
      expect(result.impact.manualCount, 1);
      expect(result.impact.subscriptionCount, 1);
      expect(_ids(c.manualNodes), <String>['k1']);
      expect(_ids(c.deletedNodes), <String>['s1']);
      expect(_poolOf(c, 'pool-main').nodeIds, <String>['k1']);
      expect(c.settings.selectedNodeId, isNull);

      c.restoreNodeDeletion(result.snapshot);

      // Manual node back in place, subscription node off the list.
      expect(_ids(c.manualNodes), <String>['m1', 'k1']);
      expect(_ids(c.visibleNodes),
          containsAll(<String>['s1', 's2', 'm1', 'k1']));
      expect(c.deletedNodes, isEmpty);
      expect(c.isNodeDeleted('s1'), isFalse);
      expect(c.nodeOverrideOf('s1')?.alias, '港订');
      expect(c.nodeOverrideOf('s1')?.deleted, isNot(isTrue));
      expect(c.nodeOverrideOf('m1')?.alias, '手动别名');

      // Every cleaned reference returns.
      final ExitPool main = _poolOf(c, 'pool-main');
      expect(main.nodeIds, <String>['m1', 's1', 'k1']);
      expect(main.selectedNodeId, 'm1');
      expect(
        main.frontChainHops,
        const <ChainHop>[ChainHop.node('m1'), ChainHop.none()],
      );
      expect(_poolOf(c, 'pool-front').frontChainHops,
          const <ChainHop>[ChainHop.node('s1')]);
      final ExitPool chain = _poolOf(c, 'pool-chain');
      expect(chain.chainNodeIds, <String>['k1', 'm1']);
      expect(chain.nodeIds, <String>['k1', 'm1']);

      expect(_policyOf(c, 'rule-pin').selectedNodeId, 'm1');
      expect(
        _policyOf(c, 'rule-pin').chainHops,
        <ChainHop>[ChainHop.node('m1'), ChainHop.node('k1')],
      );
      expect(_policyOf(c, 'rule-sub').selectedNodeId, 's1');

      expect(
        c.state.nodeChainHops['k1'],
        <ChainHop>[ChainHop.node('m1'), ChainHop.node('s1')],
      );
      expect(c.state.nodeChainHops['m1'], <ChainHop>[ChainHop.node('k1')]);
      expect(c.state.nodeDetours['k1'], 'm1');
      expect(c.isFavoriteNode('m1'), isTrue);
      expect(c.isPoolFavoriteNode('pool-main', 'm1'), isTrue);
      expect(c.isPoolFavoriteNode('pool-main', 's1'), isTrue);
      expect(c.latencyOf('m1')?.latencyMs, 11);
      expect(c.latencyOf('s1')?.latencyMs, 22);
      expect(c.settings.selectedNodeId, 'm1');
      expect(c.state.groupSelections['group-1'], 'm1');
    });
  });
}
