/// Real network diagnostics behind 工具页 链路追踪 / 泄漏检测 /
/// 解锁检测. Everything here measures something actual:
///
/// - DNS resolution via the system resolver, timed. When the TUN
///   is up this answer comes through the kernel (FakeIP included),
///   which the UI states instead of pretending otherwise.
/// - TCP handshake timing to a host:port (direct socket; labelled
///   直连握手， never as through-proxy latency).
/// - Public-IP / DNS-egress / IPv6-egress fetches, optionally via
///   the local mixed inbound (`PROXY 127.0.0.1:<mixedPort>`) so the
///   kernel's routing decides the exit, vs no HTTP proxy. Note a
///   running TUN may still capture the "direct" fetch — the UI
///   labels the two paths by what they actually are.
/// - Streaming-service reachability (HTTP status only; reachable
///   is not proof of 解锁， and the UI says so).
///
/// Fetchers are injectable so verdict logic is unit-testable
/// without a network.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class TimedLookup {
  const TimedLookup({this.addresses = const <String>[], this.ms, this.error});

  final List<String> addresses;
  final int? ms;
  final String? error;

  bool get ok => addresses.isNotEmpty;
  String? get firstV4 =>
      addresses.where((String a) => !a.contains(':')).firstOrNull;
  String? get firstV6 =>
      addresses.where((String a) => a.contains(':')).firstOrNull;
}

/// System-resolver lookup, timed. [lookup] injectable for tests.
Future<TimedLookup> lookupTimed(
  String domain, {
  Duration timeout = const Duration(seconds: 6),
  Future<List<InternetAddress>> Function(String host)? lookup,
}) async {
  final Stopwatch watch = Stopwatch()..start();
  try {
    final List<InternetAddress> result =
        await (lookup ?? InternetAddress.lookup)(domain).timeout(timeout);
    watch.stop();
    if (result.isEmpty) {
      return TimedLookup(ms: watch.elapsedMilliseconds, error: '无解析结果');
    }
    return TimedLookup(
      addresses: result.map((InternetAddress a) => a.address).toList(),
      ms: watch.elapsedMilliseconds,
    );
  } on TimeoutException {
    return const TimedLookup(error: '解析超时');
  } catch (e) {
    return TimedLookup(error: _shortError(e));
  }
}

class HandshakeResult {
  const HandshakeResult({this.ms, this.error, this.unsupported = false});

  final int? ms;
  final String? error;

  /// UDP-only endpoint: TCP handshake is meaningless, not a failure.
  final bool unsupported;

  bool get ok => ms != null;
}

/// Direct TCP connect timing to [host]:[port].
Future<HandshakeResult> tcpHandshakeTimed(
  String host,
  int port, {
  Duration timeout = const Duration(seconds: 6),
  Future<Socket> Function(String host, int port, {Duration? timeout})?
      connector,
}) async {
  if (host.trim().isEmpty || port <= 0) {
    return const HandshakeResult(error: '地址不完整');
  }
  final Stopwatch watch = Stopwatch()..start();
  Socket? socket;
  try {
    socket = await (connector ?? Socket.connect)(host, port, timeout: timeout);
    watch.stop();
    final int ms = watch.elapsedMilliseconds;
    return HandshakeResult(ms: ms < 1 ? 1 : ms);
  } on SocketException catch (e) {
    final String raw = e.osError?.message ?? e.message;
    final String lower = raw.toLowerCase();
    if (lower.contains('timed out') ||
        lower.contains('timeout') ||
        watch.elapsed >= timeout) {
      return const HandshakeResult(error: '连接超时');
    }
    return HandshakeResult(error: raw);
  } on TimeoutException {
    return const HandshakeResult(error: '连接超时');
  } catch (e) {
    return HandshakeResult(error: _shortError(e));
  } finally {
    socket?.destroy();
  }
}

class FetchResult {
  const FetchResult({this.statusCode, this.body = '', this.ms, this.error});

  final int? statusCode;
  final String body;
  final int? ms;
  final String? error;

  bool get ok => statusCode != null && error == null;
}

/// GET [url]; when [proxyPort] > 0 the request goes through the
/// local mixed inbound so kernel routing picks the exit, otherwise
/// no HTTP proxy is used (a running TUN may still capture it).
Future<FetchResult> fetchText(
  String url, {
  int proxyPort = 0,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final HttpClient client = HttpClient()
    ..connectionTimeout = timeout
    ..findProxy =
        (Uri _) => proxyPort > 0 ? 'PROXY 127.0.0.1:$proxyPort' : 'DIRECT';
  final Stopwatch watch = Stopwatch()..start();
  try {
    final HttpClientRequest request =
        await client.getUrl(Uri.parse(url)).timeout(timeout);
    request.headers.set(HttpHeaders.userAgentHeader, 'SkyLane diagnostics');
    final HttpClientResponse response = await request.close().timeout(timeout);
    final String body =
        await response.transform(utf8.decoder).join().timeout(timeout);
    watch.stop();
    return FetchResult(
      statusCode: response.statusCode,
      body: body.length > 8192 ? body.substring(0, 8192) : body,
      ms: watch.elapsedMilliseconds,
    );
  } on TimeoutException {
    return const FetchResult(error: '请求超时');
  } catch (e) {
    return FetchResult(error: _shortError(e));
  } finally {
    client.close(force: true);
  }
}

String _shortError(Object e) {
  final String raw = e.toString();
  return raw.length > 120 ? raw.substring(0, 120) : raw;
}

// ---------------------------------------------------------------------------
// Leak detection
// ---------------------------------------------------------------------------

/// Endpoints used by the leak check. ipify reports the egress IP
/// the server saw; the EDNS endpoint reports the recursive
/// resolver that asked the authoritative server — the standard
/// way to observe DNS egress from inside an app.
const String kPublicIpUrl = 'https://api.ipify.org?format=json';
const String kPublicIp64Url = 'https://api64.ipify.org?format=json';
const String kEdnsUrl = 'https://edns.ip-api.com/json';

String? parseIpifyIp(String body) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is Map && decoded['ip'] is String) {
      final String ip = (decoded['ip'] as String).trim();
      return ip.isEmpty ? null : ip;
    }
  } catch (_) {
    // Fall through: plain-text body is also accepted.
  }
  final String trimmed = body.trim();
  return InternetAddress.tryParse(trimmed)?.address;
}

/// Resolver egress from an EDNS response body: (ip, geo label).
({String ip, String geo})? parseEdnsDns(String body) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is Map && decoded['dns'] is Map) {
      final Map<dynamic, dynamic> dns = decoded['dns'] as Map;
      final String ip = dns['ip']?.toString().trim() ?? '';
      if (ip.isEmpty) return null;
      return (ip: ip, geo: dns['geo']?.toString().trim() ?? '');
    }
  } catch (_) {
    return null;
  }
  return null;
}

enum LeakVerdict { ok, warn, unknown }

class LeakItem {
  const LeakItem({
    required this.title,
    required this.verdict,
    required this.detail,
  });

  final String title;
  final LeakVerdict verdict;
  final String detail;
}

/// Pure verdict logic over the six fetched values. [connected] is
/// whether the kernel/TUN is running; without it nothing can
/// "leak" and every item is reported as a baseline instead.
List<LeakItem> leakVerdicts({
  required bool connected,
  String? directIp,
  String? proxyIp,
  String? directDns,
  String? proxyDns,
  String? directV6,
  String? proxyV6,
  required bool webrtcProtection,
}) {
  final List<LeakItem> items = <LeakItem>[];

  // Real-IP egress.
  if (proxyIp == null && directIp == null) {
    items.add(const LeakItem(
      title: '真实 IP',
      verdict: LeakVerdict.unknown,
      detail: '出口 IP 检测失败（网络不可达或超时），无法判定',
    ));
  } else if (!connected) {
    items.add(LeakItem(
      title: '真实 IP',
      verdict: LeakVerdict.unknown,
      detail: '未连接，当前出口 ${directIp ?? proxyIp} 为本机真实出口（基线）',
    ));
  } else if (proxyIp != null && directIp != null && proxyIp == directIp) {
    items.add(LeakItem(
      title: '真实 IP',
      verdict: LeakVerdict.ok,
      detail: '经混合端口与不经混合端口出口一致（$proxyIp），'
          'TUN 已接管，未见直连泄漏',
    ));
  } else if (proxyIp != null && directIp != null) {
    items.add(LeakItem(
      title: '真实 IP',
      verdict: LeakVerdict.warn,
      detail: '两条路径出口不同：经混合端口 $proxyIp，'
          '不经混合端口 $directIp。可能是分流规则让检测域名直连，'
          '也可能 TUN 未完全接管，请结合策略核对',
    ));
  } else {
    items.add(LeakItem(
      title: '真实 IP',
      verdict: LeakVerdict.unknown,
      detail: '仅一条路径检测成功（${proxyIp ?? directIp}），无法对比判定',
    ));
  }

  // DNS egress.
  if (proxyDns == null && directDns == null) {
    items.add(const LeakItem(
      title: 'DNS 泄漏',
      verdict: LeakVerdict.unknown,
      detail: 'DNS 出口检测失败，无法判定解析器是否泄漏',
    ));
  } else if (!connected) {
    items.add(LeakItem(
      title: 'DNS 泄漏',
      verdict: LeakVerdict.unknown,
      detail: '未连接，当前解析器出口 ${directDns ?? proxyDns}（基线）',
    ));
  } else if (proxyDns != null && directDns != null && proxyDns == directDns) {
    items.add(LeakItem(
      title: 'DNS 泄漏',
      verdict: LeakVerdict.ok,
      detail: '两条路径解析器出口一致（$proxyDns），DNS 已被接管',
    ));
  } else if (proxyDns != null && directDns != null) {
    items.add(LeakItem(
      title: 'DNS 泄漏',
      verdict: LeakVerdict.warn,
      detail: '解析器出口不一致：经混合端口 $proxyDns，'
          '不经混合端口 $directDns，可能有 DNS 绕过 TUN',
    ));
  } else {
    items.add(LeakItem(
      title: 'DNS 泄漏',
      verdict: LeakVerdict.unknown,
      detail: '仅一条路径检测成功（解析器 ${proxyDns ?? directDns}），无法对比判定',
    ));
  }

  // IPv6 egress.
  final bool proxyIsV6 = proxyV6?.contains(':') ?? false;
  final bool directIsV6 = directV6?.contains(':') ?? false;
  if (proxyV6 == null && directV6 == null) {
    items.add(const LeakItem(
      title: 'IPv6 泄漏',
      verdict: LeakVerdict.unknown,
      detail: 'IPv6 出口检测失败（可能当前网络无 IPv6），无法判定',
    ));
  } else if (!connected) {
    items.add(LeakItem(
      title: 'IPv6 泄漏',
      verdict: LeakVerdict.unknown,
      detail:
          directIsV6 ? '未连接，本机有 IPv6 出口 $directV6（基线）' : '未连接，未检测到 IPv6 出口（基线）',
    ));
  } else if (directIsV6 && !proxyIsV6) {
    items.add(LeakItem(
      title: 'IPv6 泄漏',
      verdict: LeakVerdict.warn,
      detail: '不经混合端口能拿到 IPv6 出口 $directV6，'
          '经代理路径没有，IPv6 可能绕过代理直连',
    ));
  } else if (directIsV6 && proxyIsV6 && directV6 != proxyV6) {
    items.add(LeakItem(
      title: 'IPv6 泄漏',
      verdict: LeakVerdict.warn,
      detail: '两条路径 IPv6 出口不同（代理 $proxyV6 / 直连 $directV6），'
          '请核对 IPv6 防泄漏与分流设置',
    ));
  } else {
    items.add(LeakItem(
      title: 'IPv6 泄漏',
      verdict: LeakVerdict.ok,
      detail: proxyIsV6 ? 'IPv6 出口经代理路径一致（$proxyV6）' : '未检测到绕过代理的 IPv6 出口',
    ));
  }

  // WebRTC: a native app has no WebRTC stack to probe; report the
  // protection setting honestly instead of faking a measurement.
  items.add(LeakItem(
    title: 'WebRTC',
    verdict: webrtcProtection ? LeakVerdict.ok : LeakVerdict.warn,
    detail: webrtcProtection
        ? 'WebRTC 防泄漏已开启（拦截 STUN 探测）。原生 App 内无法实测'
            '浏览器 WebRTC，请在浏览器中另行验证'
        : 'WebRTC 防泄漏未开启，浏览器可能通过 STUN 暴露真实 IP；'
            '可在设置中开启。原生 App 内无法实测浏览器 WebRTC',
  ));

  return items;
}

// ---------------------------------------------------------------------------
// Unlock / reachability detection
// ---------------------------------------------------------------------------

class UnlockTarget {
  const UnlockTarget(this.name, this.url);

  final String name;
  final String url;
}

/// Reachability probes. HTTP status only — a 200/3xx means the
/// service answered through the current exit, not that content is
/// unlocked for this region; the UI labels it exactly that way.
const List<UnlockTarget> kUnlockTargets = <UnlockTarget>[
  UnlockTarget('Netflix', 'https://www.netflix.com/title/80018499'),
  UnlockTarget('YouTube', 'https://www.youtube.com/'),
  UnlockTarget('Disney+', 'https://www.disneyplus.com/'),
  UnlockTarget('ChatGPT', 'https://chatgpt.com/'),
  UnlockTarget('Spotify', 'https://open.spotify.com/'),
];

String unlockStatusLabel(FetchResult result) {
  if (result.error != null) return '不可达 · ${result.error}';
  final int code = result.statusCode ?? 0;
  if (code >= 200 && code < 400) return '可达 · HTTP $code';
  if (code == 403) return '被拒绝 · HTTP 403（地区或 IP 受限的常见表现）';
  if (code == 451) return '地区受限 · HTTP 451';
  return '异常 · HTTP $code';
}
