/// Unified speed test + latency history: NodeLatency history
/// persistence (legacy JSON compatible), average/min/jitter,
/// unified failure wording, recordProbeResults write-back
/// (UDP-unsupported never overwrites), probeNodes callbacks /
/// cancellation, and the tools-page drawer reading the shared
/// latency store on open.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/ui/pages/tools_page.dart';
import 'temp_dir_cleanup.dart';

ProxyNode _node(
  String id,
  String name, {
  ProxyProtocol protocol = ProxyProtocol.vless,
}) =>
    ProxyNode(
      id: id,
      name: name,
      protocol: protocol,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

NodeLatencySample _sample(int? ms, {String source = 'tcp', String? error}) =>
    NodeLatencySample(
      checkedAt: DateTime(2026, 12, 28, 12),
      latencyMs: ms,
      source: source,
      error: error,
    );

void main() {
  group('NodeLatency history', () {
    test('legacy JSON without history seeds one sample', () {
      final NodeLatency legacy = NodeLatency.fromJson(<String, dynamic>{
        'latencyMs': 42,
        'checkedAt': '2026-12-28T10:00:00.000',
        'source': 'urltest',
      });
      expect(legacy.latencyMs, 42);
      expect(legacy.history, hasLength(1));
      expect(legacy.history.single.latencyMs, 42);
      expect(legacy.history.single.source, 'urltest');
      expect(legacy.averageMs, 42);
      expect(legacy.minMs, 42);
      expect(legacy.jitterMs, 0);
    });

    test('history round-trips and caps at maxHistory', () {
      final NodeLatency latency = NodeLatency(
        latencyMs: 30,
        checkedAt: DateTime(2026, 12, 28, 12),
        history: <NodeLatencySample>[
          for (int i = 0; i < NodeLatency.maxHistory + 5; i++) _sample(100 + i),
        ],
      );
      expect(latency.history, hasLength(NodeLatency.maxHistory));
      expect(latency.history.first.latencyMs, 105);
      final NodeLatency restored = NodeLatency.fromJson(latency.toJson());
      expect(restored.history, hasLength(NodeLatency.maxHistory));
      expect(restored.history.last.latencyMs, 124);
    });

    test('average/min/jitter ignore failed samples', () {
      final NodeLatency latency = NodeLatency(
        latencyMs: 60,
        checkedAt: DateTime(2026, 12, 28, 12),
        history: <NodeLatencySample>[
          _sample(40),
          _sample(null, error: '连接超时'),
          _sample(60),
          _sample(50),
        ],
      );
      expect(latency.sampleCount, 3);
      expect(latency.averageMs, 50);
      expect(latency.minMs, 40);
      // |60-40| and |50-60| -> mean step 15.
      expect(latency.jitterMs, 15);
    });

    test('no successful sample -> null stats', () {
      final NodeLatency latency = NodeLatency(
        checkedAt: DateTime(2026, 12, 28, 12),
        error: '连接超时',
        history: <NodeLatencySample>[_sample(null, error: '连接超时')],
      );
      expect(latency.averageMs, isNull);
      expect(latency.minMs, isNull);
      expect(latency.jitterMs, isNull);
    });

    test('failure wording: 超时 vs 未连通', () {
      expect(
        NodeLatency(error: '连接超时').failureLabel,
        LatencyLabels.timeout,
      );
      expect(
        NodeLatency(error: 'Connection refused').failureLabel,
        LatencyLabels.unreachable,
      );
      expect(NodeLatency().failureLabel, LatencyLabels.unreachable);
      expect(NodeLatency(latencyMs: 10).failureLabel, isNull);
      // Detailed reasons pass through the persisted label
      // instead of collapsing to 未连通 (same wording as the
      // live ProbeResult label, so restart changes nothing).
      for (final String reason in const <String>[
        'DNS 解析失败',
        '连接被拒绝',
        '网络不可达',
        '连接被重置',
        '代理认证失败',
        '节点地址不完整',
      ]) {
        expect(NodeLatency(error: reason).failureLabel, reason);
        expect(ProbeResult(error: reason).failureLabel, reason);
      }
      expect(NodeLatency(error: 'HTTP 407').failureLabel, 'HTTP 407');
      expect(NodeLatency(error: 'UDP 协议不支持 TCP 测速').failureLabel,
          LatencyLabels.udpUnsupported);
      expect(
        const ProbeResult(unsupported: true, error: 'UDP 协议不支持 TCP 测速')
            .failureLabel,
        LatencyLabels.udpUnsupported,
      );
      expect(
        const ProbeResult(error: '连接超时').failureLabel,
        LatencyLabels.timeout,
      );
    });

    test('freshness label', () {
      final DateTime now = DateTime(2026, 12, 28, 12);
      expect(
        latencyCheckedAgoLabel(now.subtract(const Duration(seconds: 30)),
            now: now),
        '刚刚测',
      );
      expect(
        latencyCheckedAgoLabel(now.subtract(const Duration(minutes: 5)),
            now: now),
        '5 分钟前测',
      );
      expect(
        latencyCheckedAgoLabel(now.subtract(const Duration(hours: 3)),
            now: now),
        '3 小时前测',
      );
      expect(
        latencyCheckedAgoLabel(now.subtract(const Duration(days: 2)), now: now),
        '2 天前测',
      );
    });
  });

  group('record write-back', () {
    late Directory dir;
    late AppController app;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-latency-');
      app = AppController(store: AppStore(directory: dir));
      await app.load();
      app.state.manualNodes.addAll(<ProxyNode>[
        _node('hk1', '香港 01'),
        _node('hy1', '香港 HY2', protocol: ProxyProtocol.hysteria2),
      ]);
    });

    tearDown(() async {
      await app.flushSaves();
      await dir.deleteTemp();
    });

    test('recordLatencies appends history, dedupes identical repeat', () {
      app.recordLatencies(<String, int?>{'hk1': 40});
      // Same value+source within 2 s = the urltest double-report.
      app.recordLatencies(<String, int?>{'hk1': 40});
      expect(app.latencyOf('hk1')!.history, hasLength(1));
      app.recordLatencies(<String, int?>{'hk1': 55});
      // A single failure does not overwrite the fresh success;
      // a second consecutive failure confirms it.
      final DateTime t0 = DateTime.now();
      app.recordLatencyOutcomes(
        <String, ({int? ms, String? error})>{
          'hk1': (ms: null, error: '经代理未连通'),
        },
        source: 'urltest',
        checkedAts: <String, DateTime>{
          'hk1': t0.add(const Duration(seconds: 1)),
        },
      );
      expect(app.latencyOf('hk1')!.latencyMs, 55);
      app.recordLatencyOutcomes(
        <String, ({int? ms, String? error})>{
          'hk1': (ms: null, error: '经代理未连通'),
        },
        source: 'urltest',
        checkedAts: <String, DateTime>{
          'hk1': t0.add(const Duration(seconds: 4)),
        },
      );
      final NodeLatency latency = app.latencyOf('hk1')!;
      expect(latency.history, hasLength(4));
      expect(latency.latencyMs, isNull);
      expect(latency.source, 'urltest');
      // Stats follow the latest source; no urltest success yet.
      expect(latency.averageMs, isNull);
      app.recordLatencyOutcomes(
        <String, ({int? ms, String? error})>{
          'hk1': (ms: 70, error: null),
        },
        source: 'urltest',
        checkedAts: <String, DateTime>{
          'hk1': t0.add(const Duration(seconds: 5)),
        },
      );
      expect(app.latencyOf('hk1')!.averageMs, 70);
    });

    test('recordProbeResults keeps error, skips UDP-unsupported', () async {
      app.recordLatencies(<String, int?>{'hy1': 88}, source: 'urltest');
      app.recordProbeResults(<String, ProbeResult>{
        'hk1': const ProbeResult(error: '连接超时'),
        'hy1': const ProbeResult(
          unsupported: true,
          error: 'UDP 协议不支持 TCP 测速',
        ),
      });
      // Timeout reason survives; good urltest value not overwritten.
      expect(app.latencyOf('hk1')!.failureLabel, LatencyLabels.timeout);
      expect(app.latencyOf('hy1')!.latencyMs, 88);
      expect(app.latencyOf('hy1')!.history, hasLength(1));
      await app.flushSaves();
      final AppController restored =
          AppController(store: AppStore(directory: dir));
      await restored.load();
      expect(restored.latencyOf('hk1')!.failureLabel, LatencyLabels.timeout);
      expect(restored.latencyOf('hk1')!.history, hasLength(1));
      expect(restored.latencyOf('hy1')!.latencyMs, 88);
    });
  });

  group('probeNodes', () {
    test('UDP node is unsupported, onResult fires per node', () async {
      final List<String> seen = <String>[];
      final Map<String, ProbeResult> results = await probeNodes(
        <ProxyNode>[_node('hy1', 'HY2', protocol: ProxyProtocol.hysteria2)],
        onResult: (ProxyNode node, ProbeResult result) => seen.add(node.id),
      );
      expect(seen, <String>['hy1']);
      expect(results['hy1']!.unsupported, isTrue);
      expect(results['hy1']!.failureLabel, LatencyLabels.udpUnsupported);
    });

    test('first-sweep failure is retried once and can recover', () async {
      final ServerSocket server =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((Socket socket) => socket.destroy());
      int attempts = 0;
      final ProxyNode node = ProxyNode(
        id: 'hk1',
        name: '香港 01',
        protocol: ProxyProtocol.vless,
        server: '127.0.0.1',
        port: server.port,
        uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      );
      final Map<String, ProbeResult> results = await probeNodes(
        <ProxyNode>[node],
        connector: (String host, int port, {Duration? timeout}) {
          attempts++;
          if (attempts == 1) {
            return Future<Socket>.error(
                const SocketException('Connection timed out'));
          }
          return Socket.connect(host, port, timeout: timeout);
        },
      );
      expect(attempts, 2);
      expect(results['hk1']!.ok, isTrue);
    });

    test('cancelled before start probes nothing', () async {
      final Map<String, ProbeResult> results = await probeNodes(
        <ProxyNode>[_node('hk1', '香港 01')],
        isCancelled: () => true,
      );
      expect(results, isEmpty);
    });
  });

  testWidgets('tools speed drawer shows shared latency + history on open',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    final AppController app = AppController();
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('hk1', '香港 01'),
      _node('hy1', '香港 HY2', protocol: ProxyProtocol.hysteria2),
      _node('jp1', '日本 01'),
    ];
    app.state.manualNodes.addAll(nodes);
    final DateTime fiveMinAgo =
        DateTime.now().subtract(const Duration(minutes: 5));
    app.state.nodeLatencies['hk1'] = NodeLatency(
      latencyMs: 50,
      checkedAt: fiveMinAgo,
      history: <NodeLatencySample>[
        NodeLatencySample(checkedAt: fiveMinAgo, latencyMs: 40),
        NodeLatencySample(checkedAt: fiveMinAgo, latencyMs: 60),
        NodeLatencySample(checkedAt: fiveMinAgo, latencyMs: 50),
      ],
    );
    final EngineController engine = EngineController(app: app);
    addTearDown(engine.dispose);
    engine.setNodes(nodes);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ToolsPage(
            engine: engine,
            controller: app,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    // 工具页全折叠：展开诊断与测速，测速合并入口里选节点测速。
    await tester.tap(find.byKey(const ValueKey<String>('tools-group-diag')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('测速').first);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('测速').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('立即测速全部节点').first);
    await tester.pumpAndSettle();

    // Stored value + freshness + history summary, no run needed.
    expect(find.text('50 ms'), findsOneWidget);
    expect(find.textContaining('5 分钟前测'), findsOneWidget);
    expect(
        find.textContaining('近 3 次平均 50 · 最低 40 · 抖动 ±15 ms'), findsOneWidget);
    // UDP node labelled separately; never-measured node 未测速.
    expect(find.text(LatencyLabels.udpUnsupported), findsWidgets);
    expect(find.text(LatencyLabels.untested), findsWidgets);
    expect(find.textContaining('连通 1/3'), findsOneWidget);
  });
}
