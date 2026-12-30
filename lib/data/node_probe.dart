/// Real node latency probing: TCP connect time to the node's
/// server:port. This measures reachability + handshake latency of
/// the endpoint itself (not through-proxy delay, which only the
/// kernel's urltest can report); the UI labels it as such.
/// UDP-only protocols (Hysteria2 / TUIC / WireGuard) cannot be
/// TCP-probed and return null with [ProbeResult.unsupported].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/models.dart';
import '../core/probe_auth.dart';
import 'app_store.dart';

class ProbeResult {
  const ProbeResult({this.latencyMs, this.error, this.unsupported = false});

  /// Measured TCP connect latency; null on failure/unsupported.
  final int? latencyMs;
  final String? error;
  final bool unsupported;

  bool get ok => latencyMs != null;

  /// Unified failure wording （超时 / 未连通 / UDP 不支持）; null
  /// when [ok]. Unsupported is its own category, not a failure.
  String? get failureLabel => ok
      ? null
      : unsupported
          ? LatencyLabels.udpUnsupported
          : (error?.contains('超时') ?? false)
              ? LatencyLabels.timeout
              : LatencyLabels.unreachable;
}

bool isTcpProbeable(ProxyProtocol protocol) => switch (protocol) {
      ProxyProtocol.hysteria2 ||
      ProxyProtocol.hysteria ||
      ProxyProtocol.tuic ||
      ProxyProtocol.wireguard ||
      ProxyProtocol.unknown =>
        false,
      _ => true,
    };

Future<ProbeResult> probeNode(
  ProxyNode node, {
  Duration timeout = const Duration(seconds: 5),

  /// Injectable connector (tests); defaults to [Socket.connect].
  Future<Socket> Function(String host, int port, {Duration? timeout})?
      connector,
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
    socket = await (connector ?? Socket.connect)(node.server, node.port,
        timeout: timeout);
    watch.stop();
    final int ms = watch.elapsedMilliseconds;
    return ProbeResult(latencyMs: ms < 1 ? 1 : ms);
  } on SocketException catch (e) {
    // Socket.connect's timeout surfaces as a SocketException
    // ("Connection timed out"), not a TimeoutException; normalise
    // it so the UI labels the node 超时 instead of 未连通/未测速.
    final String raw = e.osError?.message ?? e.message;
    final String lower = raw.toLowerCase();
    if (lower.contains('timed out') ||
        lower.contains('timeout') ||
        watch.elapsed >= timeout) {
      return const ProbeResult(error: '连接超时');
    }
    return ProbeResult(error: raw);
  } on TimeoutException {
    return const ProbeResult(error: '连接超时');
  } catch (e) {
    return ProbeResult(error: e.toString());
  } finally {
    socket?.destroy();
  }
}

/// Probes [nodes] with bounded concurrency (default 8 workers,
/// 5 s per-node timeout), reporting progress and each result as
/// it lands. [isCancelled] is checked before starting each node;
/// probes already in flight finish (bounded by [timeout]) and
/// their results are still returned. Returns node id -> result
/// for every node actually probed.
Future<Map<String, ProbeResult>> probeNodes(
  List<ProxyNode> input, {
  int concurrency = 8,
  Duration timeout = const Duration(seconds: 5),
  void Function(int done, int total)? onProgress,
  void Function(ProxyNode node, ProbeResult result)? onResult,
  bool Function()? isCancelled,

  /// Injectable connector (tests); defaults to [Socket.connect].
  Future<Socket> Function(String host, int port, {Duration? timeout})?
      connector,
}) async {
  // Same-id copies (a node present in several pools / duplicated
  // by a subscription refresh) must be probed once: results are
  // keyed by id, so a second copy would race the first and could
  // overwrite a good measurement with its own timeout. First
  // occurrence wins, matching pool membership order.
  final Set<String> seenIds = <String>{};
  final List<ProxyNode> nodes = <ProxyNode>[
    for (final ProxyNode node in input)
      if (seenIds.add(node.id)) node,
  ];
  final Map<String, ProbeResult> results = <String, ProbeResult>{};
  int index = 0;
  int done = 0;
  Future<void> worker() async {
    while (index < nodes.length && !(isCancelled?.call() ?? false)) {
      final ProxyNode node = nodes[index++];
      final ProbeResult result =
          await probeNode(node, timeout: timeout, connector: connector);
      results[node.id] = result;
      done++;
      onResult?.call(node, result);
      onProgress?.call(done, nodes.length);
    }
  }

  final int workers = concurrency.clamp(1, nodes.isEmpty ? 1 : nodes.length);
  await Future.wait(<Future<void>>[
    for (int i = 0; i < workers; i++) worker(),
  ]);
  // First-sweep failures are often transient: cold DNS, carrier
  // NAT, and 8 simultaneous SYNs to the same host getting rate
  // limited look exactly like dead nodes, yet the same nodes
  // pass once connected (kernel urltest dials with its own
  // resolver and pacing). Retry each failure once at low
  // concurrency before reporting it as unreachable.
  // UDP-unsupported is not a failure and is never retried.
  final List<ProxyNode> retry = <ProxyNode>[
    for (final ProxyNode node in nodes)
      if (results[node.id] case final ProbeResult r)
        if (!r.ok && !r.unsupported) node,
  ];
  if (retry.isNotEmpty && !(isCancelled?.call() ?? false)) {
    int retryIndex = 0;
    Future<void> retryWorker() async {
      while (retryIndex < retry.length &&
          !(isCancelled?.call() ?? false)) {
        final ProxyNode node = retry[retryIndex++];
        final ProbeResult result =
            await probeNode(node, timeout: timeout, connector: connector);
        results[node.id] = result;
        onResult?.call(node, result);
      }
    }

    await Future.wait(<Future<void>>[
      for (int i = 0; i < (retry.length < 2 ? retry.length : 2); i++)
        retryWorker(),
    ]);
  }
  return results;
}


/// Data-plane health probe for the local mixed inbound: TCP
/// connect + SOCKS5 greeting offering no-auth and
/// username/password. A listening-but-wedged kernel that accepts
/// TCP yet never answers the greeting is exactly the failure
/// this catches, which a bare connect check would call healthy.
///
/// The mixed inbound requires auth (reserved probe users), so
/// the kernel picks username/password and the probe answers
/// with the unified internal credential
/// ([resolveInternalProxyCredential]: ordinary local user on
/// loopback, LAN credential when LAN sharing occupies the
/// port) — a no-auth-only greeting would be refused (0xFF) by
/// a perfectly healthy kernel. Any well-formed SOCKS reply
/// counts as alive, including an auth rejection: that is a
/// configuration fact a kernel restart cannot fix, not a
/// wedged data plane. Never throws.
Future<bool> probeMixedPort(
  int port, {
  String host = '127.0.0.1',
  Duration timeout = const Duration(seconds: 3),

  /// Injectable connector (tests); defaults to [Socket.connect].
  Future<Socket> Function(String host, int port, {Duration? timeout})?
      connector,
}) async {
  if (port <= 0 || port > 65535) return false;
  Socket? socket;
  StreamSubscription<List<int>>? sub;
  try {
    socket = await (connector ?? Socket.connect)(host, port, timeout: timeout);
    final List<int> buffer = <int>[];
    bool closed = false;
    Completer<void> changed = Completer<void>();
    void wake() {
      if (!changed.isCompleted) changed.complete();
      changed = Completer<void>();
    }

    sub = socket.listen(
      (List<int> data) {
        buffer.addAll(data);
        wake();
      },
      onError: (_) {
        closed = true;
        wake();
      },
      onDone: () {
        closed = true;
        wake();
      },
    );
    Future<bool> waitFor(int bytes) async {
      final Stopwatch watch = Stopwatch()..start();
      while (buffer.length < bytes && !closed) {
        final Duration left = timeout - watch.elapsed;
        if (left <= Duration.zero) return false;
        final Future<void> next = changed.future;
        if (buffer.length >= bytes || closed) break;
        try {
          await next.timeout(left);
        } on TimeoutException {
          return false;
        }
      }
      return buffer.length >= bytes;
    }

    // VER=5, two methods: no-auth (0x00), username/password (0x02).
    socket.add(const <int>[0x05, 0x02, 0x00, 0x02]);
    await socket.flush().timeout(timeout);
    if (!await waitFor(2)) return false;
    if (buffer[0] != 0x05) return false;
    if (buffer[1] != 0x02) {
      // No-auth accepted, or 0xFF no acceptable method: either
      // way the kernel answered coherently.
      return true;
    }
    final InternalProxyCredential credential =
        resolveInternalProxyCredential(port: port)!;
    // SOCKS5 credential fields are length-prefixed bytes (max
    // 255); a longer LAN credential truncates and is rejected,
    // which still proves the data plane answers (see doc).
    List<int> field(String value) {
      final List<int> bytes = utf8.encode(value);
      return bytes.length <= 255 ? bytes : bytes.sublist(0, 255);
    }

    final List<int> user = field(credential.username);
    final List<int> pass = field(credential.password);
    socket.add(<int>[0x01, user.length, ...user, pass.length, ...pass]);
    await socket.flush().timeout(timeout);
    if (!await waitFor(4)) return false;
    // Auth sub-negotiation reply: VER=1, STATUS (0 = success).
    // A rejection still proves the data plane is answering.
    return buffer[2] == 0x01;
  } catch (_) {
    return false;
  } finally {
    await sub?.cancel();
    socket?.destroy();
  }
}
