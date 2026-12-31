import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/data/subscription_service.dart';
import 'temp_dir_cleanup.dart';

const String _ss =
    'ss://YWVzLTI1Ni1nY206cGFzc3dvcmQ=@hk.example.com:8388#HK-01';
const String _trojan =
    'trojan://secret@jp.example.com:443?sni=jp.example.com#JP-01';

void main() {
  group('subscription update keeps all, clears old', () {
    late Directory dir;
    late HttpServer server;
    late String subUrl;
    String body = '';

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-test-');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      subUrl = 'http://127.0.0.1:${server.port}/sub';
      server.listen((HttpRequest request) {
        request.response.write(body);
        request.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await dir.deleteTemp();
    });

    AppController controller() => AppController(
          store: AppStore(directory: dir),
          fetcher: SubscriptionFetcher(
            timeout: const Duration(seconds: 5),
          ),
        );

    test('update keeps exact repeats, reports counts, carries ids', () async {
      body = '$_ss\n$_trojan';
      final AppController c = controller();
      await c.load();
      final (FetchedSubscription fetched, ParseResult parsed) =
          await c.previewUrl(subUrl);
      final ImportReport imported = c.commitUrlImport(
        url: subUrl,
        name: '机场',
        scope: ImportScopeNames.nodesOnly,
        fetched: fetched,
        parsed: parsed,
      );
      expect(imported.nodeCount, 2);
      expect(imported.parsedNodeCount, 2);
      expect(imported.skippedCount, 0);
      final String ssId =
          c.subscriptions.single.nodes.firstWhere((n) => n.name == 'HK-01').id;

      // Update payload: the ss node twice (exact repeat), trojan
      // renamed (parser id moves), plus one unsupported entry.
      body = '$_ss\n$_ss\n'
          'trojan://secret@jp.example.com:443?sni=jp.example.com#JP-改名\n'
          'snell://whatever';
      final ImportReport updated = await c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesOnly,
      );
      expect(updated.previousNodeCount, 2);
      expect(updated.parsedNodeCount, 3);
      expect(updated.nodeCount, 3, reason: 'exact repeat kept, no de-dupe');
      expect(updated.skippedCount, 1);
      final List<ProxyNode> nodes = c.subscriptions.single.nodes;
      expect(nodes, hasLength(3));
      expect(nodes.map((ProxyNode n) => n.id).toSet(), hasLength(3));
      // Same endpoint keeps its old id (pool/latency continuity);
      // the identical second copy gets its own id; the renamed
      // trojan also reuses its id via config identity.
      expect(nodes.first.id, ssId);
      expect(nodes[1].id, isNot(ssId));
      expect(nodes.last.name, 'JP-改名');
      await c.flushSaves();
    });

    test('update clears old nodes, keeps manual, cleans stale pool refs',
        () async {
      body = '$_ss\n$_trojan';
      final AppController c = controller();
      await c.load();
      final (FetchedSubscription fetched, ParseResult parsed) =
          await c.previewUrl(subUrl);
      c.commitUrlImport(
        url: subUrl,
        name: '机场',
        scope: ImportScopeNames.nodesOnly,
        fetched: fetched,
        parsed: parsed,
      );
      final String ssId =
          c.subscriptions.single.nodes.firstWhere((n) => n.name == 'HK-01').id;
      final String trojanId =
          c.subscriptions.single.nodes.firstWhere((n) => n.name == 'JP-01').id;
      // Self-built node: must survive every subscription update.
      final ProxyNode manual = manualProxyNode(
        name: '自建',
        protocol: ProxyProtocol.socks,
        server: 'home.example.com',
        port: 1080,
      );
      c.addManualNode(manual);
      c.toggleFavoriteNode(trojanId);
      c.setSelectedNodeId(trojanId);
      c.setActiveProfile(RoutingProfile(
        id: 'profile-test',
        name: '测试',
        pools: <ExitPool>[
          ExitPool(
            id: 'pool-1',
            name: '池',
            nodeIds: <String>[ssId, trojanId, manual.id],
            excludedNodeIds: <String>[trojanId],
            selectedNodeId: trojanId,
          ),
        ],
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'policy-1',
            name: '策略',
            flowClass: FlowClass(id: 'class-1', name: '类'),
            poolId: 'pool-1',
            selectedNodeId: trojanId,
          ),
        ],
      ));

      // New payload: ss stays (renamed, same config), trojan gone.
      body = 'ss://YWVzLTI1Ni1nY206cGFzc3dvcmQ=@hk.example.com:8388#HK-新名';
      final ImportReport updated = await c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesOnly,
      );
      expect(updated.previousNodeCount, 2);
      expect(updated.nodeCount, 1);
      // Old subscription nodes cleared, replaced by the new one;
      // the surviving endpoint reconciles to its old id.
      expect(c.subscriptions.single.nodes.single.id, ssId);
      expect(c.subscriptions.single.nodes.single.name, 'HK-新名');
      // Manual node untouched.
      expect(c.manualNodes.single.id, manual.id);
      // Stale references to the removed trojan are cleaned and
      // counted: pool member + exclusion + pool pick + policy
      // pick + favourite + global selection.
      expect(updated.staleReferencesCleaned, 6);
      final RoutingProfile profile = c.state.activeProfile!;
      expect(profile.pools.single.nodeIds, <String>[ssId, manual.id]);
      expect(profile.pools.single.excludedNodeIds, isEmpty);
      expect(profile.pools.single.selectedNodeId, isNull);
      expect(profile.policies.single.selectedNodeId, isNull);
      expect(c.isFavoriteNode(trojanId), isFalse);
      expect(c.settings.selectedNodeId, isNull);
      await c.flushSaves();
    });
  });

  group('compiler keeps duplicate-id nodes', () {
    test('same id twice compiles to two outbounds with distinct tags', () {
      ProxyNode node(String name, String server) => ProxyNode(
            id: 'same-id',
            name: name,
            protocol: ProxyProtocol.trojan,
            server: server,
            port: 443,
            password: 'secret',
            options: const <String, dynamic>{'tls': true},
          );
      final List<ProxyNode> nodes = <ProxyNode>[
        node('HK-01', 'hk.example.com'),
        node('HK-01', 'hk2.example.com'),
      ];
      final Map<String, dynamic> config =
          compileConfig(recommendedProfile(), nodes);
      final List<dynamic> outbounds = config['outbounds'] as List<dynamic>;
      final List<String> tags = <String>[
        for (final dynamic o in outbounds)
          if (o is Map && o['type'] == 'trojan') o['tag'] as String,
      ];
      expect(tags, hasLength(2));
      expect(tags.toSet(), hasLength(2));
      final tags2 = compileTags(recommendedProfile(), nodes);
      expect(tags2.tagToNodeId.values.toSet(), <String>{'same-id'});
      expect(tags2.tagToNodeId.keys.toSet(), tags.toSet());
    });
  });

  group('speed-test timeout labelling', () {
    test('timeout result persists and renders 超时, not 未测速', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-test-');
      addTearDown(() => dir.deleteTemp());
      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      final ProxyNode node = parseSubscription(_trojan).nodes.single;

      // Never measured.
      expect(
        exitNodeOf(node, sourceName: '机场', latency: c.latencyOf(node.id))
            .latencyLabel,
        '未测速',
      );

      c.recordProbeResults(<String, ProbeResult>{
        node.id: const ProbeResult(error: '连接超时'),
      });
      expect(c.latencyOf(node.id)?.failureLabel, '超时');
      expect(
        exitNodeOf(node, sourceName: '机场', latency: c.latencyOf(node.id))
            .latencyLabel,
        '超时',
      );
      await c.flushSaves();

      // Survives a restart (shared store round-trip).
      final AppController c2 = AppController(store: AppStore(directory: dir));
      await c2.load();
      expect(c2.latencyOf(node.id)?.failureLabel, '超时');

      // urltest timeout wording maps to 超时 too.
      c.recordLatencyOutcomes(
        <String, ({int? ms, String? error})>{
          node.id: (ms: null, error: '经代理测速超时'),
        },
        source: 'urltest',
      );
      expect(c.latencyOf(node.id)?.failureLabel, '超时');

      // UDP-unsupported never overwrites the recorded failure.
      c.recordProbeResults(<String, ProbeResult>{
        node.id: const ProbeResult(unsupported: true, error: 'UDP'),
      });
      expect(c.latencyOf(node.id)?.failureLabel, '超时');
    });

    test('socket connect timeout labels 超时, refusal labels 连接被拒绝', () async {
      final ProxyNode node = ProxyNode(
        id: 'bh',
        name: 'BH',
        protocol: ProxyProtocol.trojan,
        server: '192.0.2.1',
        port: 443,
        password: 'secret',
      );
      // Socket.connect's timeout surfaces as SocketException with
      // an English "timed out" message, not TimeoutException.
      final ProbeResult timedOut = await probeNode(
        node,
        connector: (String host, int port, {Duration? timeout}) async =>
            throw const SocketException('Connection timed out'),
      );
      expect(timedOut.ok, isFalse);
      expect(timedOut.failureLabel, '超时');

      final ProbeResult refused = await probeNode(
        node,
        connector: (String host, int port, {Duration? timeout}) async =>
            throw const SocketException('Connection refused'),
      );
      // Detailed reason, not collapsed to 未连通.
      expect(refused.failureLabel, '连接被拒绝');
    });
  });
}
