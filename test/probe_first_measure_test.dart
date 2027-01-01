/// Lane B (#141后）: fresh-install first measure + probe
/// correctness — no ledger / no latencies after import, connect
/// measures every due pool (exit via kernel group, others
/// per-node de-duplicated, manual-only nodes via TCP), failure
/// suppression is per node, old failures never overwrite new
/// successes, unreported members are not timeouts, probe
/// concurrency is 4 with global de-dupe, failure reasons are
/// detailed, and session aggregates carry the TCP/UDP split.
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'temp_dir_cleanup.dart';

ProxyNode node(String id) => ProxyNode(
      id: id,
      name: id.toUpperCase(),
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.skylane.app/kernel');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final List<String> urlTestTags = <String>[];

  setUp(() {
    urlTestTags.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'prepareVpn' => true,
        'start' => true,
        'stop' => true,
        'urlTestGroup' => () {
            final args = call.arguments as Map<dynamic, dynamic>?;
            urlTestTags.add('${args?['groupTag']}');
            return true;
          }(),
        'getStatus' => <String, Object?>{
            'state': 'starting',
            'sinceEpochMs': 0,
            'coreVersion': '1.14.11',
          },
        _ => null,
      };
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> waitFor(bool Function() condition, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('timed out waiting for $what');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  void sendFrames(EngineController engine) {
    engine.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
      uplinkBytes: 0,
      downlinkBytes: 0,
      uplinkBps: 0,
      downlinkBps: 0,
    )));
    engine.debugIngestKernelEvent(const KernelGroupsEvent(<KernelGroup>[]));
  }

  void report(EngineController engine, String tag, Map<String, int> delays) {
    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      KernelGroup(
        tag: tag,
        type: 'urltest',
        selected: delays.keys.first,
        items: <KernelGroupItem>[
          for (final MapEntry<String, int> e in delays.entries)
            KernelGroupItem(
              tag: e.key,
              type: 'vless',
              urlTestDelayMs: e.value,
              urlTestTimeSec: nowSec,
            ),
        ],
      ),
    ]));
  }

  test(
      'fresh install: no ledger/latency, connect first-measures '
      'exit + dedicated + manual-only nodes, de-duplicated', () async {
    final dir = await Directory.systemTemp.createTemp('skylane-fresh');
    addTearDown(() => dir.deleteTemp());
    // 清数据/新装模拟： empty store, default settings
    // (connectProbeEnabled defaults on), no latencies at all.
    final app = AppController(store: AppStore(directory: dir));
    addTearDown(app.dispose);
    expect(app.settings.connectProbeEnabled, isTrue);
    final List<ProxyNode> nodes = <ProxyNode>[
      node('hk1'),
      node('hk2'),
      node('jp1'),
      node('sg1'),
    ];
    app.state.manualNodes.addAll(nodes);
    for (final ProxyNode n in nodes) {
      expect(app.latencyOf(n.id), isNull);
    }

    final List<String> perNodeProbed = <String>[];
    int inFlight = 0;
    int maxInFlight = 0;
    final List<String> tcpProbed = <String>[];
    final engine = EngineController(
      app: app,
      store: MemoryEngineStateStore(),
      rulesetBudget: const Duration(milliseconds: 50),
      exitProbeRetryDelays: const <Duration>[Duration(milliseconds: 10)],
      nodeUrlProbe: (ProxyNode n, String url) async {
        perNodeProbed.add(n.id);
        inFlight++;
        if (inFlight > maxInFlight) maxInFlight = inFlight;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        inFlight--;
        return const ProbeResult(latencyMs: 66);
      },
      nodeBatchProbe: (List<ProxyNode> batch) async {
        tcpProbed.addAll(batch.map((ProxyNode n) => n.id));
        return <String, ProbeResult>{
          for (final ProxyNode n in batch)
            n.id: const ProbeResult(latencyMs: 44),
        };
      },
    );
    addTearDown(engine.dispose);
    await Future<void>.delayed(Duration.zero);
    engine.setProfile(engine.profile.copyWith(
      pools: <ExitPool>[
        // Template/final pool (exit) + dedicated pool sharing
        // hk1 + a manual-only pool whose node no urltest pool
        // covers.
        ExitPool(id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1', 'hk2']),
        ExitPool(id: 'pool-b', name: 'PoolB', nodeIds: <String>['hk1', 'jp1']),
        ExitPool(
          id: 'pool-m',
          name: 'PoolM',
          nodeIds: <String>['sg1'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'sg1',
        ),
      ],
      finalPoolId: 'pool-a',
      policies: <FlowPolicy>[
        for (final String poolId in <String>['pool-b', 'pool-m'])
          FlowPolicy(
            id: 'rule-$poolId',
            name: 'rule-$poolId',
            flowClass: FlowClass(
              id: 'c-$poolId',
              name: 'c-$poolId',
              domainSuffixes: <String>['$poolId.example'],
            ),
            poolId: poolId,
            sharedExit: true,
          ),
      ],
    ));
    expect(await engine.connect(), isTrue);
    engine.debugIngestKernelEvent(
        const KernelStateEvent(KernelState.running, null));
    sendFrames(engine);

    // Exit pool via kernel group; dedicated pool per node.
    await waitFor(() => urlTestTags.contains('PoolA'), 'exit kernel probe');
    await waitFor(() => perNodeProbed.isNotEmpty, 'dedicated per-node probe');
    report(engine, 'PoolA', <String, int>{'HK1': 80, 'HK2': 90});
    await waitFor(() => app.latencyOf('sg1') != null, 'manual-only TCP probe');
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // Every node measured exactly once across paths: hk1 is
    // kernel-covered, so the dedicated sweep must not re-probe
    // it per node; jp1 per node; sg1 TCP.
    expect(perNodeProbed, <String>['jp1']);
    expect(tcpProbed, <String>['sg1']);
    expect(app.latencyOf('hk1')?.latencyMs, 80);
    expect(app.latencyOf('hk2')?.latencyMs, 90);
    expect(app.latencyOf('jp1')?.latencyMs, 66);
    expect(app.latencyOf('sg1')?.latencyMs, 44);
    expect(maxInFlight, lessThanOrEqualTo(4));
    // Manual pin never moves for latency.
    expect(engine.profile.poolById('pool-m')?.selectedNodeId, 'sg1');
    // Nothing due right after the first sweep.
    expect(engine.debugRunProbeSchedulerTick(), isEmpty);
  });

  test('old failure report does not overwrite a newer success', () async {
    final dir = await Directory.systemTemp.createTemp('skylane-stale');
    addTearDown(() => dir.deleteTemp());
    final app = AppController(store: AppStore(directory: dir));
    addTearDown(app.dispose);
    app.state.manualNodes.add(node('hk1'));
    app.recordLatencies(<String, int?>{'hk1': 70}, source: 'urltest');
    final engine = EngineController(
      app: app,
      store: MemoryEngineStateStore(),
      rulesetBudget: const Duration(milliseconds: 50),
      nodeUrlProbe: (ProxyNode n, String url) async => null,
    );
    addTearDown(engine.dispose);
    await Future<void>.delayed(Duration.zero);
    engine.setProfile(engine.profile.copyWith(
      pools: <ExitPool>[
        ExitPool(id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1']),
      ],
      finalPoolId: 'pool-a',
    ));
    final int oldSec = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 600;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      KernelGroup(
        tag: 'PoolA',
        type: 'urltest',
        selected: 'HK1',
        items: <KernelGroupItem>[
          KernelGroupItem(
            tag: 'HK1',
            type: 'vless',
            urlTestDelayMs: 0,
            urlTestTimeSec: oldSec,
          ),
        ],
      ),
    ]));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(app.latencyOf('hk1')?.latencyMs, 70);
    // Store-level stale guard too.
    app.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        'hk1': (ms: null, error: '经代理未连通'),
      },
      source: 'urltest',
      checkedAts: <String, DateTime>{
        'hk1': DateTime.now().subtract(const Duration(minutes: 5)),
      },
    );
    expect(app.latencyOf('hk1')?.latencyMs, 70);
  });

  test('probeNodes: concurrency 4, global de-dupe, detailed reasons', () async {
    final ServerSocket server =
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((Socket socket) => socket.destroy());
    ProxyNode local(String id) => ProxyNode(
          id: id,
          name: id,
          protocol: ProxyProtocol.vless,
          server: '127.0.0.1',
          port: server.port,
          uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
        );
    int inFlight = 0;
    int maxInFlight = 0;
    int dials = 0;
    Future<Socket> connector(String host, int port, {Duration? timeout}) async {
      dials++;
      inFlight++;
      if (inFlight > maxInFlight) maxInFlight = inFlight;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final Socket socket = await Socket.connect(host, port, timeout: timeout);
      inFlight--;
      return socket;
    }

    final List<ProxyNode> nodes = <ProxyNode>[
      for (int i = 0; i < 10; i++) local('n$i'),
    ];
    // Two concurrent sweeps over the same members (template +
    // dedicated) dial each node once.
    final List<Map<String, ProbeResult>> both =
        await Future.wait(<Future<Map<String, ProbeResult>>>[
      probeNodes(nodes, connector: connector),
      probeNodes(nodes, connector: connector),
    ]);
    expect(both[0].length, 10);
    expect(both[1].length, 10);
    expect(dials, 10);
    expect(maxInFlight, lessThanOrEqualTo(4));

    final ProbeResult refused = await probeNode(
      local('x'),
      connector: (String host, int port, {Duration? timeout}) =>
          Future<Socket>.error(const SocketException('Connection refused')),
    );
    expect(refused.failureLabel, '连接被拒绝');
    final ProbeResult dns = await probeNode(
      local('y'),
      connector: (String host, int port, {Duration? timeout}) =>
          Future<Socket>.error(
              const SocketException('Failed host lookup: x.example.com')),
    );
    expect(dns.failureLabel, 'DNS 解析失败');
  });

  test('session aggregates carry tcp/udp bytes and connections', () {
    final engine = EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    KernelConnectionEvent event(
      String id,
      String network,
      int up,
      int down,
    ) =>
        KernelConnectionEvent(
          type: 0,
          id: id,
          uplinkDelta: up,
          downlinkDelta: down,
          outbound: 'HK1',
          outboundType: 'vless',
          rule: '',
          domain: 'example.com',
          destination: '1.2.3.4:443',
          network: network,
          chain: const <String>['HK1', 'PoolA'],
        );
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
        <KernelConnectionEvent>[event('c1', 'tcp', 100, 900)]));
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
        <KernelConnectionEvent>[event('c2', 'udp', 50, 50)]));
    // Update on c1 adds TCP bytes without a new connection.
    engine.debugIngestKernelEvent(KernelConnectionsEvent(
        <KernelConnectionEvent>[event('c1', 'tcp', 0, 1000)]));

    final SessionDestination dest = engine.sessionDestinations.single;
    expect(dest.connections, 2);
    expect(dest.tcpConnections, 1);
    expect(dest.udpConnections, 1);
    expect(dest.tcpBytes, 2000);
    expect(dest.udpBytes, 100);
    expect(dest.totalBytes, 2100);

    final SessionAppTraffic app = engine.sessionAppTraffic.single;
    expect(app.tcpConnections, 1);
    expect(app.udpConnections, 1);
    expect(app.tcpBytes, 2000);
    expect(app.udpBytes, 100);
  });
}
