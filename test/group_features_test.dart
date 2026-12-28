import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/data/share_link.dart';

ProxyNode _node(String id, String server, int port,
        {ProxyProtocol protocol = ProxyProtocol.vless}) =>
    ProxyNode(
      id: id,
      name: id,
      protocol: protocol,
      server: server,
      port: port,
      uuid: '00000000-0000-4000-8000-000000000001',
    );

void main() {
  group('node probe', () {
    test('measures a real local TCP endpoint', () async {
      final ServerSocket server =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((Socket s) => s.destroy());
      final ProbeResult r =
          await probeNode(_node('a', '127.0.0.1', server.port));
      expect(r.ok, isTrue);
      expect(r.latencyMs, greaterThan(0));
    });

    test('closed port fails, UDP protocol unsupported', () async {
      final ServerSocket server =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final int port = server.port;
      await server.close();
      final ProbeResult r = await probeNode(_node('a', '127.0.0.1', port),
          timeout: const Duration(seconds: 2));
      expect(r.ok, isFalse);
      final ProbeResult udp = await probeNode(_node('b', '127.0.0.1', port,
          protocol: ProxyProtocol.hysteria2));
      expect(udp.unsupported, isTrue);
    });
  });

  test('latencies and detours persist in StoredState JSON', () {
    final StoredState state = StoredState(
      nodeLatencies: <String, NodeLatency>{
        'n1': NodeLatency(latencyMs: 42, checkedAt: DateTime(2026, 12, 28)),
        'n2': NodeLatency(checkedAt: DateTime(2026, 12, 28)),
      },
      nodeDetours: <String, String>{'n1': 'n2'},
    );
    final StoredState back = StoredState.fromJson(state.toJson());
    expect(back.nodeLatencies['n1']?.latencyMs, 42);
    expect(back.nodeLatencies['n2']?.latencyMs, isNull);
    expect(back.nodeDetours['n1'], 'n2');
    // Older state files without the keys still load.
    expect(StoredState.fromJson(<String, dynamic>{}).nodeLatencies, isEmpty);
  });

  test('compiler emits chain detour and drops cycles', () {
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('a', 'a.example.com', 443),
      _node('b', 'b.example.com', 443),
    ];
    final Map<String, dynamic> config = compileConfig(
      recommendedProfile(),
      nodes,
      detourByNodeId: <String, String>{'a': 'b'},
    );
    final List<dynamic> outbounds = config['outbounds'] as List<dynamic>;
    final Map<dynamic, dynamic> a = outbounds
        .whereType<Map<dynamic, dynamic>>()
        .firstWhere((Map<dynamic, dynamic> o) => o['tag'] == 'a');
    expect(a['detour'], 'b');

    final Map<String, dynamic> cyclic = compileConfig(
      recommendedProfile(),
      nodes,
      detourByNodeId: <String, String>{'a': 'b', 'b': 'a'},
    );
    for (final dynamic o in cyclic['outbounds'] as List<dynamic>) {
      expect((o as Map<dynamic, dynamic>)['detour'], isNull);
    }
  });

  test('share link carries real endpoint and credentials', () {
    final String link = shareLinkOf(_node('a', 'a.example.com', 8443));
    expect(link, startsWith('vless://00000000-'));
    expect(link, contains('@a.example.com:8443'));
  });
}
