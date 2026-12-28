/// Real node latency probing: TCP connect time to the node's
/// server:port. This measures reachability + handshake latency of
/// the endpoint itself (not through-proxy delay, which only the
/// kernel's urltest can report); the UI labels it as such.
/// UDP-only protocols (Hysteria2 / TUIC / WireGuard) cannot be
/// TCP-probed and return null with [ProbeResult.unsupported].
library;

import 'dart:async';
import 'dart:io';

import '../core/models.dart';

class ProbeResult {
  const ProbeResult({this.latencyMs, this.error, this.unsupported = false});

  /// Measured TCP connect latency; null on failure/unsupported.
  final int? latencyMs;
  final String? error;
  final bool unsupported;

  bool get ok => latencyMs != null;
}

bool isTcpProbeable(ProxyProtocol protocol) => switch (protocol) {
      ProxyProtocol.hysteria2 ||
      ProxyProtocol.tuic ||
      ProxyProtocol.wireguard ||
      ProxyProtocol.unknown =>
        false,
      _ => true,
    };

Future<ProbeResult> probeNode(
  ProxyNode node, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  if (!isTcpProbeable(node.protocol)) {
    return const ProbeResult(unsupported: true, error: 'UDP 协议不支持 TCP 测速');
  }
  if (node.server.trim().isEmpty || node.port <= 0) {
    return const ProbeResult(error: '节点地址不完整');
  }
  final Stopwatch watch = Stopwatch()..start();
  Socket? socket;
  try {
    socket = await Socket.connect(node.server, node.port, timeout: timeout);
    watch.stop();
    final int ms = watch.elapsedMilliseconds;
    return ProbeResult(latencyMs: ms < 1 ? 1 : ms);
  } on SocketException catch (e) {
    return ProbeResult(error: e.osError?.message ?? e.message);
  } on TimeoutException {
    return const ProbeResult(error: '连接超时');
  } catch (e) {
    return ProbeResult(error: e.toString());
  } finally {
    socket?.destroy();
  }
}

/// Probes [nodes] with bounded concurrency, reporting progress as
/// each result lands. Returns node id -> result.
Future<Map<String, ProbeResult>> probeNodes(
  List<ProxyNode> nodes, {
  int concurrency = 8,
  Duration timeout = const Duration(seconds: 5),
  void Function(int done, int total)? onProgress,
}) async {
  final Map<String, ProbeResult> results = <String, ProbeResult>{};
  int index = 0;
  int done = 0;
  Future<void> worker() async {
    while (index < nodes.length) {
      final ProxyNode node = nodes[index++];
      results[node.id] = await probeNode(node, timeout: timeout);
      done++;
      onProgress?.call(done, nodes.length);
    }
  }

  final int workers = concurrency.clamp(1, nodes.isEmpty ? 1 : nodes.length);
  await Future.wait(<Future<void>>[
    for (int i = 0; i < workers; i++) worker(),
  ]);
  return results;
}
