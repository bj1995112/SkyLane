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
import 'dart:math';

import '../core/local_proxy_client.dart';
import 'geo_names_zh.dart';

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
/// no HTTP proxy is used and the request is a direct baseline
/// (this app's traffic never enters the TUN, connected or not).
/// The mixed inbound requires auth (probe_auth.dart); diagnostics
/// present the unified internal credential for the running mode
/// (ordinary local user, or LAN credential when LAN sharing
/// occupies the port), so they keep following normal policy
/// routing exactly as before.
Future<FetchResult> fetchText(
  String url, {
  int proxyPort = 0,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final HttpClient client = HttpClient()..connectionTimeout = timeout;
  applyLocalProxy(client, port: proxyPort);
  final Stopwatch watch = Stopwatch()..start();
  // [timeout] is the whole-request budget, not a per-stage one:
  // DNS/connect, response headers and body share it, so one
  // attempt can never stretch to ~3x the stated timeout on a
  // slow-drip path (which is what made multi-source probe
  // rounds unpredictable). Each stage gets only what is left.
  Duration remaining() {
    final Duration left = timeout - watch.elapsed;
    if (left <= Duration.zero) throw TimeoutException('请求超时');
    return left;
  }

  try {
    final HttpClientRequest request =
        await client.getUrl(Uri.parse(url)).timeout(remaining());
    request.headers.set(HttpHeaders.userAgentHeader, 'SkyLane diagnostics');
    final HttpClientResponse response =
        await request.close().timeout(remaining());
    final String body =
        await response.transform(utf8.decoder).join().timeout(remaining());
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
const String kPublicIpGeoJsUrl = 'https://ipv4.geojs.io/v1/ip.json';
const String kPublicIpCloudflareTraceUrl =
    'https://www.cloudflare.com/cdn-cgi/trace';

/// IPv6-only egress endpoints (AAAA-only hosts). The dual-stack
/// api64 host must NOT be used to detect an IPv6 exit: with the
/// default DNS strategy prefer_ipv4 the kernel dials it over
/// IPv4, it answers with the IPv4 exit, and the v6 check then
/// discards that as "not IPv6" — showing 未检测到 even when the
/// node has a working IPv6 exit (other clients querying an
/// IPv6-only host see it fine on the same node). An AAAA-only
/// host forces the dial onto IPv6; failure then honestly means
/// no IPv6 egress on that path.
const String kPublicIp6Url = 'https://api6.ipify.org?format=json';
const String kPublicIp6GeoJsUrl = 'https://ipv6.geojs.io/v1/ip/geo.json';

/// More AAAA-only IPv6 echo hosts (plain-text body, parsed by
/// [parseIpifyIp]). Two sources were not enough for the direct
/// baseline: on networks where api6.ipify.org and
/// ipv6.geojs.io are both slow/filtered directly, both timed
/// out and the whole IPv6 verdict collapsed to 无法判定 even
/// though the host had a working IPv6 exit. icanhazip is
/// Cloudflare-run, 6.ipw.cn is a domestic (CN) echo that stays
/// reachable where foreign hosts time out on the direct path,
/// and ident.me is an independent long-running echo. All are
/// family-locked hostnames (AAAA-only), never dual-stack, so
/// an answer can only have arrived over IPv6.
const String kPublicIp6IcanhazipUrl = 'https://ipv6.icanhazip.com/';
const String kPublicIp6IpwUrl = 'https://6.ipw.cn/';
const String kPublicIp6IdentMeUrl = 'https://v6.ident.me/';

/// Ordered IPv6-exit sources: first success wins, failure or a
/// slow first source auto-switches to the next. The two
/// historically-timing-out foreign hosts no longer gate the
/// round alone: Cloudflare-run icanhazip and domestic ipw.cn
/// sit ahead of geojs so a direct baseline usually lands
/// before the slowest sources are even tried.
const List<String> kPublicIp6Urls = <String>[
  kPublicIp6Url,
  kPublicIp6IcanhazipUrl,
  kPublicIp6IpwUrl,
  kPublicIp6GeoJsUrl,
  kPublicIp6IdentMeUrl,
];

/// Hard cap for one whole IPv6 [fetchPublicIp] round (all
/// sources plus the timeout retry pass). Five sources at the
/// default 6s first-pass timeout already need 30s when every
/// dial is filtered; the budget leaves room for one longer
/// retry of the earliest timed-out source instead of letting
/// the round run unbounded, and any source the budget cuts
/// off is reported as such, never silently dropped.
const Duration kPublicIp6ProbeBudget = Duration(seconds: 36);

/// Per-source timeout for the IPv6 retry pass: longer than the
/// first pass, because a source that merely needed a few more
/// seconds (slow AAAA dial through TUN / filtered path) is
/// exactly the case the retry exists for. Still bounded by
/// [kPublicIp6ProbeBudget].
const Duration kPublicIp6RetryTimeout = Duration(seconds: 10);

/// One EDNS probe URL. Per ip-api's DNS-JSON documentation the
/// probe must use a fresh `[32 random alphanumeric].edns.ip-api.com`
/// host: the name has never existed, so no cache (system, kernel
/// DNS cache / FakeIP store, or the service's own 60-second result
/// cache) can answer it and the authoritative server really sees
/// which recursive resolver asked. The bare `edns.ip-api.com/json`
/// host instead relies on a redirect to a generated host, and two
/// paths probing the same fixed name can share one cached
/// resolution — both make a direct-vs-proxy comparison read as
/// "same resolver" even when one path leaked. Every call here
/// therefore mints a new host; never reuse a returned URL for a
/// second path. [random] is injectable for tests.
String ednsProbeUrl({Random? random}) {
  final Random rng = random ?? Random.secure();
  const String alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final String label = String.fromCharCodes(<int>[
    for (int i = 0; i < 32; i++)
      alphabet.codeUnitAt(rng.nextInt(alphabet.length)),
  ]);
  return 'https://$label.edns.ip-api.com/json';
}

/// A fresh [ednsProbeUrl] on every read, so existing call sites
/// that fetch `kEdnsUrl` per path each get an independent probe
/// name instead of sharing one fixed (cacheable) host.
String get kEdnsUrl => ednsProbeUrl();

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

/// Result of one public-IP probe round. [error] keeps every
/// source's failure reason when no source answered, so the UI
/// can say why a path is 未测到 instead of a bare 无法判定.
class PublicIpProbe {
  const PublicIpProbe({this.ip, this.error, this.source});

  final String? ip;
  final String? error;
  final String? source;
}

typedef PublicIpFetcher = Future<FetchResult> Function(
  String url, {
  int proxyPort,
  Duration timeout,
});

String? parseCloudflareTraceIp(String body) {
  for (final String line in body.split('\n')) {
    final String trimmed = line.trim();
    if (trimmed.startsWith('ip=')) {
      return InternetAddress.tryParse(trimmed.substring(3).trim())?.address;
    }
  }
  return null;
}

/// Multi-source public-IP probe for one path (direct baseline
/// or mixed port). A single ipify request used to decide the
/// whole verdict: on networks where api.ipify.org is slow or
/// unreachable directly (while the EDNS probe on the same path
/// succeeds), the direct baseline stayed 未测到 forever and
/// every comparison collapsed to 无法判定. Sources now fall
/// back serially — ipify → GeoJS IP-only → Cloudflare trace
/// for IPv4, and the five AAAA-only hosts in [kPublicIp6Urls]
/// for IPv6 — so the real address reaches a second provider
/// only when the first actually failed. The address family is
/// validated: an IPv4 answer never counts as an IPv6 exit or
/// vice versa.
///
/// IPv6 rounds additionally retry: a source that timed out
/// (the observed direct-baseline failure — api6 and geojs both
/// 请求超时 at 6s) is tried once more with the longer
/// [kPublicIp6RetryTimeout], in source order, while the whole
/// round stays inside [kPublicIp6ProbeBudget]. Fast failures
/// (HTTP error, wrong family, refused) are not retried: they
/// already answered. When nothing succeeds, [PublicIpProbe.error]
/// names every source with its own reason — including a retry
/// outcome, or 未尝试 when the budget cut a source off — so the
/// UI never collapses five distinct failures into a bare
/// 无法判定.
Future<PublicIpProbe> fetchPublicIp({
  int proxyPort = 0,
  bool ipv6 = false,
  Duration timeout = const Duration(seconds: 6),
  PublicIpFetcher? fetcher,
}) async {
  final PublicIpFetcher fetch = fetcher ??
      ((String url,
              {int proxyPort = 0,
              Duration timeout = const Duration(seconds: 10)}) =>
          fetchText(url, proxyPort: proxyPort, timeout: timeout));
  final List<(String, String, String? Function(String))> sources = ipv6
      ? <(String, String, String? Function(String))>[
          ('api6.ipify.org', kPublicIp6Url, parseIpifyIp),
          ('ipv6.icanhazip.com', kPublicIp6IcanhazipUrl, parseIpifyIp),
          ('6.ipw.cn', kPublicIp6IpwUrl, parseIpifyIp),
          ('ipv6.geojs.io', kPublicIp6GeoJsUrl, parseIpifyIp),
          ('v6.ident.me', kPublicIp6IdentMeUrl, parseIpifyIp),
        ]
      : <(String, String, String? Function(String))>[
          ('api.ipify.org', kPublicIpUrl, parseIpifyIp),
          ('ipv4.geojs.io', kPublicIpGeoJsUrl, parseIpifyIp),
          (
            'cloudflare.com',
            kPublicIpCloudflareTraceUrl,
            parseCloudflareTraceIp
          ),
        ];

  String reasonOf(String source, FetchResult result) => result.error != null
      ? '$source ${result.error}'
      : (result.statusCode ?? 0) >= 400
          ? '$source HTTP ${result.statusCode}'
          : '$source 无有效${ipv6 ? ' IPv6' : ' IPv4'} 结果';
  bool isTimeout(FetchResult result) {
    final String error = result.error?.toLowerCase() ?? '';
    return error.contains('超时') || error.contains('timeout');
  }

  final Stopwatch watch = Stopwatch()..start();
  Duration budgetLeft() => kPublicIp6ProbeBudget - watch.elapsed;

  // Per-source failure reasons, indexed like [sources]; a
  // retry overwrites its source's entry with the combined
  // outcome so each source appears exactly once.
  final List<String?> failures = List<String?>.filled(sources.length, null);
  final List<int> timedOut = <int>[];

  Future<PublicIpProbe?> attempt(int index, Duration attemptTimeout,
      {required bool retry}) async {
    final (String source, String url, String? Function(String) parse) =
        sources[index];
    final FetchResult result =
        await fetch(url, proxyPort: proxyPort, timeout: attemptTimeout);
    final String? ip =
        result.ok && (result.statusCode ?? 0) < 400 ? parse(result.body) : null;
    if (ip != null && ip.contains(':') == ipv6) {
      return PublicIpProbe(ip: ip, source: source);
    }
    final String reason = reasonOf(source, result);
    failures[index] = retry ? '$reason（重试 1 次仍未测到）' : reason;
    if (!retry && isTimeout(result)) timedOut.add(index);
    return null;
  }

  for (int i = 0; i < sources.length; i++) {
    Duration attemptTimeout = timeout;
    if (ipv6) {
      final Duration left = budgetLeft();
      if (left < const Duration(seconds: 2)) {
        failures[i] =
            '${sources[i].$1} 未尝试（总时限 ${kPublicIp6ProbeBudget.inSeconds}s 已用完）';
        continue;
      }
      if (attemptTimeout > left) attemptTimeout = left;
    }
    final PublicIpProbe? probe = await attempt(i, attemptTimeout, retry: false);
    if (probe != null) return probe;
  }

  // IPv6 timeout retry pass: longer per-source wait, earliest
  // source first, hard-capped by the remaining budget. A
  // retry the budget cannot fund keeps its first-pass reason
  // (already recorded above) instead of vanishing.
  if (ipv6) {
    for (final int i in timedOut) {
      final Duration left = budgetLeft();
      if (left < const Duration(seconds: 3)) break;
      final Duration wanted =
          timeout > kPublicIp6RetryTimeout ? timeout : kPublicIp6RetryTimeout;
      final Duration retryTimeout = wanted > left ? left : wanted;
      final PublicIpProbe? probe = await attempt(i, retryTimeout, retry: true);
      if (probe != null) return probe;
    }
  }

  return PublicIpProbe(
    error: failures.whereType<String>().join('；'),
  );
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

enum LeakVerdict {
  ok,
  warn,
  unknown,

  /// Measured information that is deliberately NOT a leak
  /// verdict (the EDNS node-side resolver): shown for context,
  /// never counted as a pass or a failure.
  info,
}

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

/// Country part of an EDNS geo label ("Frankfurt, Germany" ->
/// "Germany"); null when the label carries no usable country.
String? ednsGeoCountry(String? geo) {
  final String g = geo?.trim() ?? '';
  if (g.isEmpty) return null;
  final String last = g.split(',').last.trim();
  return last.isEmpty ? null : last;
}

/// What the measured path is supposed to do, shared by every
/// leak verdict in the app （首页徽章 / 工具页泄漏检测 / 网络诊断
/// 汇总） so the three can never disagree on direction again:
/// a proxy exit DIFFERENT from the direct baseline is the
/// normal, healthy result; the SAME exit is the suspect trace
/// (unless direct/block was the design).
enum ExitExpectation { proxy, direct, block }

/// Outcome of comparing one measured exit against the direct
/// baseline under an [ExitExpectation].
enum ExitVsDirect {
  /// Proxy exit differs from direct: traffic left via the pool.
  different,

  /// Proxy exit equals direct: suspect bypass / not via pool.
  same,

  /// The measured path returned no exit at all.
  missingExit,

  /// Exit measured but no direct baseline to compare against.
  missingDirect,

  /// Direct was the design; matching the baseline is expected.
  expectedDirect,

  /// Block was the design and no exit was measured: expected.
  expectedBlock,

  /// Block was the design but an exit WAS measured: the block
  /// did not hold, or the probe never went through that pool.
  exitDespiteBlock,
}

/// The single shared exit-vs-direct comparison. [exitIp] is the
/// exit measured through the selected pool / mixed port,
/// [directIp] the same-round direct baseline.
ExitVsDirect compareExitVsDirect({
  required String? exitIp,
  required String? directIp,
  ExitExpectation expectation = ExitExpectation.proxy,
}) {
  switch (expectation) {
    case ExitExpectation.block:
      return exitIp == null
          ? ExitVsDirect.expectedBlock
          : ExitVsDirect.exitDespiteBlock;
    case ExitExpectation.direct:
      return exitIp == null
          ? ExitVsDirect.missingExit
          : ExitVsDirect.expectedDirect;
    case ExitExpectation.proxy:
      if (exitIp == null) return ExitVsDirect.missingExit;
      if (directIp == null) return ExitVsDirect.missingDirect;
      return exitIp == directIp ? ExitVsDirect.same : ExitVsDirect.different;
  }
}

/// Pure verdict logic over the six fetched values, using the
/// same direction as the home badge ([compareExitVsDirect]):
/// 经混合端口出口与直连基线不同 = 正常，一致 = 疑似未走代理。
/// [connected] is whether the kernel/TUN is running; without
/// it nothing can "leak" and every item is a baseline instead.
/// [mixedAvailable] is false when the local mixed inbound is
/// closed/unavailable: the "proxy" fetches then never happened
/// (or would just repeat the direct path), so no comparison is
/// possible and connected items are unknown, never ok.
/// [expectsDirect]/[expectsBlock] state that the measured path
/// is meant to be direct / blocked, so matching the baseline /
/// measuring nothing is expected rather than a leak.
/// [ipv6Mode] is the settings three-state so a by-design
/// direct or blocked IPv6 is not flagged.
///
/// The EDNS values are reported as 节点解析器 information only:
/// fetched through the selected pool / mixed port, the EDNS
/// answer shows the pool node's own resolver, not the kernel
/// DNS egress, so it cannot prove or disprove a DNS leak and
/// is never given a 强/弱泄漏 verdict here.
List<LeakItem> leakVerdicts({
  required bool connected,
  bool mixedAvailable = true,
  bool expectsDirect = false,
  bool expectsBlock = false,
  String ipv6Mode = 'tunnel',
  String? directIp,
  String? proxyIp,
  String? directDns,
  String? proxyDns,
  String? directDnsGeo,
  String? proxyDnsGeo,
  String? directV6,
  String? proxyV6,
  String? directIpError,
  String? proxyIpError,
  String? directV6Error,
  String? proxyV6Error,
  required bool webrtcProtection,

  /// UI language for the EDNS geo label inside details (the
  /// detail copy itself is Chinese until translated); English
  /// UI keeps the provider's geo text verbatim. Verdict logic
  /// is unaffected either way.
  bool chinese = true,
}) {
  final List<LeakItem> items = <LeakItem>[];
  const String noMixed = '本地混合端口关闭或不可用，无法对比两条路径，'
      '请在设置中开启混合端口后重测';
  final ExitExpectation expectation = expectsBlock
      ? ExitExpectation.block
      : expectsDirect
          ? ExitExpectation.direct
          : ExitExpectation.proxy;

  String dnsLabel(String? ip, String? geo) => geo == null || geo.trim().isEmpty
      ? '$ip'
      : '$ip（${geoFreeformLabel(geo, chinese: chinese)}）';

  String reason(String? error) =>
      error == null || error.trim().isEmpty ? '' : '（$error）';

  // Real-IP egress (TCP exit vs direct baseline).
  if (!connected) {
    items.add(LeakItem(
      title: '真实 IP',
      verdict: LeakVerdict.unknown,
      detail: directIp == null && proxyIp == null
          ? '未连接，出口 IP 检测失败（网络不可达或超时），无法判定'
          : '未连接，当前出口 ${directIp ?? proxyIp} 为本机真实出口（基线）',
    ));
  } else if (!mixedAvailable) {
    items.add(LeakItem(
      title: '真实 IP',
      verdict: LeakVerdict.unknown,
      detail: '不经混合端口出口 ${directIp ?? '未测到'}；$noMixed',
    ));
  } else {
    switch (compareExitVsDirect(
      exitIp: proxyIp,
      directIp: directIp,
      expectation: expectation,
    )) {
      case ExitVsDirect.different:
        items.add(LeakItem(
          title: '真实 IP',
          verdict: LeakVerdict.ok,
          detail: '经混合端口出口 $proxyIp 与直连基线 $directIp 不同，'
              '未见直连泄漏迹象（判定范围：TCP 出口）',
        ));
      case ExitVsDirect.same:
        items.add(LeakItem(
          title: '真实 IP',
          verdict: LeakVerdict.warn,
          detail: '经混合端口与不经混合端口出口一致（$proxyIp），'
              '疑似未走代理出口 / 直连泄漏；若分流规则让检测域名直连'
              '则属预期，请结合策略核对',
        ));
      case ExitVsDirect.expectedDirect:
        items.add(LeakItem(
          title: '真实 IP',
          verdict: LeakVerdict.ok,
          detail: '预计直连 · 非泄漏：经混合端口出口 $proxyIp，'
              '与直连基线一致属预期',
        ));
      case ExitVsDirect.expectedBlock:
        items.add(const LeakItem(
          title: '真实 IP',
          verdict: LeakVerdict.ok,
          detail: '预计拦截 · 非泄漏：经混合端口未测到出口，'
              '属预期拦截而非泄漏 / 失败',
        ));
      case ExitVsDirect.exitDespiteBlock:
        items.add(LeakItem(
          title: '真实 IP',
          verdict: LeakVerdict.warn,
          detail: '预计拦截但经混合端口仍测到出口 $proxyIp，'
              '疑似拦截未生效或未走所选出口',
        ));
      case ExitVsDirect.missingExit:
        items.add(LeakItem(
          title: '真实 IP',
          verdict: LeakVerdict.unknown,
          detail: '经混合端口出口未测到${reason(proxyIpError)}（不经混合端口 '
              '${directIp ?? '亦未测到'}），部分未测到，无法判定',
        ));
      case ExitVsDirect.missingDirect:
        items.add(LeakItem(
          title: '真实 IP',
          verdict: LeakVerdict.unknown,
          detail: '直连基线未测到${reason(directIpError)}（经混合端口出口 $proxyIp），'
              '部分未测到，无法对比判定。可点开始检测重试；直连探测源在当前网络不可达时，'
              '没有基线就不能判定是否泄漏',
        ));
    }
  }

  // Node resolver (EDNS): information only, never a DNS-leak
  // verdict — via the pool it observes the node's resolver,
  // not the kernel DNS egress.
  const String dnsScope = 'EDNS 经所选路径看到的是节点侧解析器，'
      '不是内核 DNS 出口，未据此判定 DNS 泄漏';
  if (proxyDns == null && directDns == null) {
    items.add(const LeakItem(
      title: '节点解析器（EDNS）',
      verdict: LeakVerdict.info,
      detail: '节点解析器未测到（EDNS 无结果）；$dnsScope',
    ));
  } else if (!connected) {
    items.add(LeakItem(
      title: '节点解析器（EDNS）',
      verdict: LeakVerdict.info,
      detail: '未连接，当前解析器出口 '
          '${dnsLabel(directDns ?? proxyDns, directDnsGeo ?? proxyDnsGeo)}'
          '（基线）；$dnsScope',
    ));
  } else if (!mixedAvailable) {
    items.add(LeakItem(
      title: '节点解析器（EDNS）',
      verdict: LeakVerdict.info,
      detail: '不经混合端口解析器出口 ${dnsLabel(directDns, directDnsGeo)}；'
          '混合端口关闭，未测经混合端口一侧；$dnsScope',
    ));
  } else {
    items.add(LeakItem(
      title: '节点解析器（EDNS）',
      verdict: LeakVerdict.info,
      detail: '经混合端口节点解析器 '
          '${proxyDns == null ? '未测到' : dnsLabel(proxyDns, proxyDnsGeo)}，'
          '不经混合端口 '
          '${directDns == null ? '未测到' : dnsLabel(directDns, directDnsGeo)}；'
          '$dnsScope',
    ));
  }

  // IPv6 egress, same direction: equal to the direct baseline
  // is the suspect trace, different is healthy, and a missing
  // side is 部分未测到 — never a pass and never a warning on
  // its own (a pool without v6 egress is not a leak).
  final bool proxyIsV6 = proxyV6?.contains(':') ?? false;
  final bool directIsV6 = directV6?.contains(':') ?? false;
  if (!connected) {
    items.add(LeakItem(
      title: 'IPv6 泄漏',
      verdict: LeakVerdict.unknown,
      detail:
          directIsV6 ? '未连接，本机有 IPv6 出口 $directV6（基线）' : '未连接，未检测到 IPv6 出口（基线）',
    ));
  } else if (!mixedAvailable) {
    items.add(LeakItem(
      title: 'IPv6 泄漏',
      verdict: LeakVerdict.unknown,
      detail: '不经混合端口出口 ${directV6 ?? '未测到'}；$noMixed',
    ));
  } else if (expectation == ExitExpectation.block) {
    items.add(proxyIsV6
        ? LeakItem(
            title: 'IPv6 泄漏',
            verdict: LeakVerdict.warn,
            detail: '预计拦截但经混合端口仍测到 IPv6 出口 $proxyV6，'
                '疑似拦截未生效或未走所选出口',
          )
        : const LeakItem(
            title: 'IPv6 泄漏',
            verdict: LeakVerdict.ok,
            detail: '预计拦截 · 非泄漏：经混合端口未测到 IPv6 出口，属预期拦截',
          ));
  } else if (expectation == ExitExpectation.direct || ipv6Mode == 'direct') {
    items.add(proxyIsV6
        ? LeakItem(
            title: 'IPv6 泄漏',
            verdict: LeakVerdict.ok,
            detail: 'IPv6 预计直连 · 非泄漏：经混合端口 IPv6 出口 $proxyV6，'
                '与直连基线一致属预期',
          )
        : const LeakItem(
            title: 'IPv6 泄漏',
            verdict: LeakVerdict.unknown,
            detail: 'IPv6 按设置直连，但本轮未测到 IPv6 出口，'
                '部分未测到，无法判定',
          ));
  } else if (ipv6Mode == 'block') {
    if (proxyIsV6 && directIsV6 && proxyV6 == directV6) {
      items.add(LeakItem(
        title: 'IPv6 泄漏',
        verdict: LeakVerdict.warn,
        detail: 'IPv6 出口与直连基线一致（$proxyV6），'
            '疑似 IPv6 裸奔绕过出口池',
      ));
    } else if (proxyIsV6) {
      items.add(LeakItem(
        title: 'IPv6 泄漏',
        verdict: LeakVerdict.unknown,
        detail: 'IPv6 按设置拦截，经混合端口测到 IPv6 出口 $proxyV6'
            '（与直连基线不同），不据此判定泄漏',
      ));
    } else if (directIsV6) {
      items.add(const LeakItem(
        title: 'IPv6 泄漏',
        verdict: LeakVerdict.ok,
        detail: 'IPv6 按设置拦截，经混合端口未测到 IPv6 出口属预期',
      ));
    } else {
      items.add(const LeakItem(
        title: 'IPv6 泄漏',
        verdict: LeakVerdict.unknown,
        detail: '两条路径均未测到 IPv6 出口，部分未测到，无法判定',
      ));
    }
  } else {
    switch (compareExitVsDirect(
      exitIp: proxyIsV6 ? proxyV6 : null,
      directIp: directIsV6 ? directV6 : null,
    )) {
      case ExitVsDirect.different:
        items.add(LeakItem(
          title: 'IPv6 泄漏',
          verdict: LeakVerdict.ok,
          detail: '经混合端口 IPv6 出口 $proxyV6 与直连基线 $directV6 不同，'
              '未见 IPv6 裸奔迹象',
        ));
      case ExitVsDirect.same:
        items.add(LeakItem(
          title: 'IPv6 泄漏',
          verdict: LeakVerdict.warn,
          detail: 'IPv6 出口与直连基线一致（$proxyV6），'
              '疑似 IPv6 裸奔绕过出口池',
        ));
      case ExitVsDirect.missingExit:
        items.add(LeakItem(
          title: 'IPv6 泄漏',
          verdict: LeakVerdict.unknown,
          detail: directIsV6
              ? '直连有 IPv6 出口 $directV6，经混合端口未测到 IPv6 出口'
                  '${reason(proxyV6Error)}（节点可能不支持 IPv6 或被拦截），'
                  '部分未测到，无法判定'
              : '两条路径均未测到 IPv6 出口${reason(directV6Error)}，'
                  '部分未测到，无法判定',
        ));
      case ExitVsDirect.missingDirect:
        items.add(LeakItem(
          title: 'IPv6 泄漏',
          verdict: LeakVerdict.unknown,
          detail: '经混合端口 IPv6 出口 $proxyV6，直连基线未测到 IPv6'
              '${reason(directV6Error)}，部分未测到，无法对比判定',
        ));
      case ExitVsDirect.expectedDirect:
      case ExitVsDirect.expectedBlock:
      case ExitVsDirect.exitDespiteBlock:
        // Unreachable: expectation is proxy in this branch.
        items.add(const LeakItem(
          title: 'IPv6 泄漏',
          verdict: LeakVerdict.unknown,
          detail: 'IPv6 出口无法判定',
        ));
    }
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
  const UnlockTarget(
    this.name,
    this.url, {
    this.category = '',
    this.defaultEnabled = true,
  });

  final String name;
  final String url;

  /// Panel grouping (流媒体 / AI / 社交 / 通用); empty for customs.
  final String category;

  /// The original five probes run by default; later additions are
  /// opt-in (stored in `AppSettings.extraEnabledUnlockTargets`) so
  /// expanding the catalogue does not silently change a run.
  final bool defaultEnabled;
}

/// One site in the single site registry: the only place a
/// built-in site is declared. [kUnlockTargets] (reachability
/// probes) and [kProbeDomainPresets] (candidate-domain chips in
/// 链路追踪 / 网络诊断 / 匹配模拟） are both derived from
/// [kSiteRegistry], so a site that appears in both (Google,
/// YouTube, GitHub, X, Telegram, Netflix, ChatGPT…) is declared
/// once instead of drifting between two hand-kept lists.
class SiteEntry {
  const SiteEntry(
    this.name, {
    this.unlockUrl,
    this.unlockCategory = '',
    this.defaultUnlockEnabled = true,
    this.probeDomain,
    this.probeGroup,
    this.probeOrder = 0,
  });

  final String name;

  /// Reachability probe URL; null for probe-only sites.
  final String? unlockUrl;

  /// Panel grouping (流媒体 / AI / 社交 / 通用); empty when the
  /// site has no reachability probe.
  final String unlockCategory;

  /// See [UnlockTarget.defaultEnabled].
  final bool defaultUnlockEnabled;

  /// Candidate domain for the probe chips; may differ from the
  /// [unlockUrl] host (ChatGPT probes chat.openai.com but the
  /// reachability check requests chatgpt.com). Null when the
  /// site is not offered as a candidate domain.
  final String? probeDomain;

  /// Chip grouping （国内 / 国外）; null iff [probeDomain] is null.
  final String? probeGroup;

  /// Position inside [probeGroup], so the derived presets keep
  /// their established chip order regardless of registry order.
  final int probeOrder;

  bool get inUnlock => unlockUrl != null;
  bool get inProbePresets => probeDomain != null;

  String? get unlockHost =>
      unlockUrl == null ? null : Uri.parse(unlockUrl!).host;

  UnlockTarget get unlockTarget => UnlockTarget(
        name,
        unlockUrl!,
        category: unlockCategory,
        defaultEnabled: defaultUnlockEnabled,
      );
}

/// The single registry of built-in sites, in reachability-panel
/// order with probe-only sites appended. Add a site here once;
/// both derived lists below pick it up.
const List<SiteEntry> kSiteRegistry = <SiteEntry>[
  // 流媒体 (original defaults first)
  SiteEntry('Netflix',
      unlockUrl: 'https://www.netflix.com/title/80018499',
      unlockCategory: '流媒体',
      probeDomain: 'www.netflix.com',
      probeGroup: '国外',
      probeOrder: 6),
  SiteEntry('YouTube',
      unlockUrl: 'https://www.youtube.com/',
      unlockCategory: '流媒体',
      probeDomain: 'www.youtube.com',
      probeGroup: '国外',
      probeOrder: 1),
  SiteEntry('Disney+',
      unlockUrl: 'https://www.disneyplus.com/', unlockCategory: '流媒体'),
  SiteEntry('Spotify',
      unlockUrl: 'https://open.spotify.com/', unlockCategory: '流媒体'),
  SiteEntry('HBO Max',
      unlockUrl: 'https://www.max.com/',
      unlockCategory: '流媒体',
      defaultUnlockEnabled: false),
  SiteEntry('Prime Video',
      unlockUrl: 'https://www.primevideo.com/',
      unlockCategory: '流媒体',
      defaultUnlockEnabled: false),
  SiteEntry('Hulu',
      unlockUrl: 'https://www.hulu.com/',
      unlockCategory: '流媒体',
      defaultUnlockEnabled: false),
  // AI
  SiteEntry('ChatGPT',
      unlockUrl: 'https://chatgpt.com/',
      unlockCategory: 'AI',
      probeDomain: 'chat.openai.com',
      probeGroup: '国外',
      probeOrder: 2),
  SiteEntry('Gemini',
      unlockUrl: 'https://gemini.google.com/',
      unlockCategory: 'AI',
      defaultUnlockEnabled: false),
  SiteEntry('Claude',
      unlockUrl: 'https://claude.ai/',
      unlockCategory: 'AI',
      defaultUnlockEnabled: false),
  // 社交
  SiteEntry('TikTok',
      unlockUrl: 'https://www.tiktok.com/',
      unlockCategory: '社交',
      defaultUnlockEnabled: false),
  SiteEntry('Instagram',
      unlockUrl: 'https://www.instagram.com/',
      unlockCategory: '社交',
      defaultUnlockEnabled: false),
  SiteEntry('X',
      unlockUrl: 'https://x.com/',
      unlockCategory: '社交',
      defaultUnlockEnabled: false,
      probeDomain: 'x.com',
      probeGroup: '国外',
      probeOrder: 5),
  SiteEntry('Telegram',
      unlockUrl: 'https://web.telegram.org/',
      unlockCategory: '社交',
      defaultUnlockEnabled: false,
      probeDomain: 'web.telegram.org',
      probeGroup: '国外',
      probeOrder: 7),
  SiteEntry('Discord',
      unlockUrl: 'https://discord.com/',
      unlockCategory: '社交',
      defaultUnlockEnabled: false),
  SiteEntry('Reddit',
      unlockUrl: 'https://www.reddit.com/',
      unlockCategory: '社交',
      defaultUnlockEnabled: false),
  // 通用
  SiteEntry('Google',
      unlockUrl: 'https://www.google.com/',
      unlockCategory: '通用',
      defaultUnlockEnabled: false,
      probeDomain: 'www.google.com',
      probeGroup: '国外',
      probeOrder: 0),
  SiteEntry('GitHub',
      unlockUrl: 'https://github.com/',
      unlockCategory: '通用',
      defaultUnlockEnabled: false,
      probeDomain: 'github.com',
      probeGroup: '国外',
      probeOrder: 3),
  // Probe-only candidate domains （国内 + 国外参考站）.
  SiteEntry('哔哩哔哩',
      probeDomain: 'www.bilibili.com', probeGroup: '国内', probeOrder: 0),
  SiteEntry('百度',
      probeDomain: 'www.baidu.com', probeGroup: '国内', probeOrder: 1),
  SiteEntry('淘宝',
      probeDomain: 'www.taobao.com', probeGroup: '国内', probeOrder: 2),
  SiteEntry('QQ', probeDomain: 'www.qq.com', probeGroup: '国内', probeOrder: 3),
  SiteEntry('知乎',
      probeDomain: 'www.zhihu.com', probeGroup: '国内', probeOrder: 4),
  SiteEntry('网易云音乐',
      probeDomain: 'music.163.com', probeGroup: '国内', probeOrder: 5),
  SiteEntry('Wikipedia',
      probeDomain: 'www.wikipedia.org', probeGroup: '国外', probeOrder: 4),
  SiteEntry('Example',
      probeDomain: 'www.example.com', probeGroup: '国外', probeOrder: 8),
];

/// Reachability probes, derived from [kSiteRegistry]. HTTP
/// status only — a 200/3xx means the service answered through
/// the current exit, not that content is unlocked for this
/// region; the UI labels it exactly that way.
final List<UnlockTarget> kUnlockTargets = List<UnlockTarget>.unmodifiable(
  kSiteRegistry
      .where((SiteEntry e) => e.inUnlock)
      .map((SiteEntry e) => e.unlockTarget),
);

/// Reachability panel categories in registry order.
final List<String> kUnlockCategories = List<String>.unmodifiable(
  <String>{
    for (final SiteEntry e in kSiteRegistry)
      if (e.inUnlock) e.unlockCategory,
  },
);

/// Candidate domains for 链路追踪 / 网络诊断 / 匹配模拟 dropdowns,
/// derived from [kSiteRegistry] (group and chip order preserved
/// via [SiteEntry.probeGroup] / [SiteEntry.probeOrder]). Users
/// can add their own (persisted in
/// `AppSettings.customProbeDomains`).
final Map<String, List<String>> kProbeDomainPresets =
    Map<String, List<String>>.unmodifiable(<String, List<String>>{
  for (final String group in <String>['国内', '国外'])
    group: List<String>.unmodifiable(
      (kSiteRegistry.where((SiteEntry e) => e.probeGroup == group).toList()
            ..sort((SiteEntry a, SiteEntry b) =>
                a.probeOrder.compareTo(b.probeOrder)))
          .map((SiteEntry e) => e.probeDomain!),
    ),
});

/// The registry entry owning [domain] as its probe domain or
/// reachability host, if any.
SiteEntry? siteEntryForDomain(String domain) {
  final String? normalized = normalizeProbeDomain(domain);
  if (normalized == null) return null;
  for (final SiteEntry entry in kSiteRegistry) {
    if (entry.probeDomain == normalized || entry.unlockHost == normalized) {
      return entry;
    }
  }
  return null;
}

bool isPresetProbeDomain(String domain) =>
    kProbeDomainPresets.values.any((List<String> g) => g.contains(domain));

/// Normalises a typed probe domain (strips scheme/path/port);
/// null when it cannot be a domain.
String? normalizeProbeDomain(String raw) {
  String value = raw.trim().toLowerCase();
  value = value
      .replaceFirst(RegExp(r'^https?://'), '')
      .split('/')
      .first
      .split(':')
      .first;
  if (value.isEmpty || !value.contains('.') || value.contains(' ')) {
    return null;
  }
  return value;
}

/// Reachability verdict only: 可达 / 不可达 plus the HTTP code.
/// A refusal (403/451/…) is reported as 不可达 with its code —
/// this probe cannot tell whether content is region-unlocked,
/// so the label never implies that it can.
String unlockStatusLabel(FetchResult result) {
  if (result.error != null) return '不可达 · ${result.error}';
  final int code = result.statusCode ?? 0;
  if (code >= 200 && code < 400) return '可达 · HTTP $code';
  return '不可达 · HTTP $code';
}

// ---------------------------------------------------------------------------
// Unlock target selection (customisable, persisted in AppSettings)
// ---------------------------------------------------------------------------

/// A user-added unlock/reachability target. Built-in targets live
/// in [kUnlockTargets]; disabling one stores its name in
/// `AppSettings.disabledUnlockTargets`, custom ones persist whole.
class CustomUnlockTarget {
  const CustomUnlockTarget({
    required this.name,
    required this.url,
    this.enabled = true,
  });

  final String name;
  final String url;
  final bool enabled;

  CustomUnlockTarget copyWith({bool? enabled}) => CustomUnlockTarget(
        name: name,
        url: url,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'url': url,
        'enabled': enabled,
      };

  factory CustomUnlockTarget.fromJson(Map<String, dynamic> json) =>
      CustomUnlockTarget(
        name: json['name']?.toString() ?? '',
        url: json['url']?.toString() ?? '',
        enabled: json['enabled'] != false,
      );
}

/// Normalises a user-typed unlock URL: bare domains get https://.
/// Returns null when it cannot be a fetchable http(s) URL.
String? normalizeUnlockUrl(String raw) {
  String value = raw.trim();
  if (value.isEmpty) return null;
  if (!value.contains('://')) value = 'https://$value';
  final Uri? uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      !uri.host.contains('.')) {
    return null;
  }
  return uri.toString();
}

/// Host domain of a custom target, normalised like a probe
/// domain; null when the URL has no usable host.
String? customTargetDomain(CustomUnlockTarget target) =>
    normalizeProbeDomain(target.url);

/// Every domain a built-in site already owns (probe domain or
/// reachability host); custom sites never re-list these.
final Set<String> _builtinSiteDomains = <String>{
  for (final SiteEntry e in kSiteRegistry) ...<String>[
    if (e.probeDomain != null) e.probeDomain!,
    if (e.unlockHost != null) e.unlockHost!,
  ],
};

/// Candidate domains to show in the probe dropdown: the user's
/// saved customs plus the host of every custom reachability
/// target, de-duplicated and without preset domains. A custom
/// site added in one place therefore shows up as a candidate
/// everywhere these dropdowns are fed the merged list, instead of
/// the same site being maintained in two lists. The persisted
/// fields (`customProbeDomains` / `customUnlockTargets`) are
/// unchanged; this is a read-time union over them.
List<String> mergedCustomProbeDomains({
  required List<String> customProbeDomains,
  required List<CustomUnlockTarget> customUnlockTargets,
}) {
  final Set<String> seen = <String>{};
  final List<String> result = <String>[];
  void add(String? domain, {required bool skipBuiltin}) {
    if (domain == null || isPresetProbeDomain(domain)) return;
    if (skipBuiltin && _builtinSiteDomains.contains(domain)) return;
    if (seen.add(domain)) result.add(domain);
  }

  for (final String domain in customProbeDomains) {
    add(normalizeProbeDomain(domain), skipBuiltin: false);
  }
  for (final CustomUnlockTarget target in customUnlockTargets) {
    add(customTargetDomain(target), skipBuiltin: true);
  }
  return result;
}

/// Custom reachability targets to show in the panel: the saved
/// customs plus one entry per saved candidate domain that is
/// not already represented. Candidate-derived entries start
/// disabled — appearing in the list is global, but joining a
/// probe run stays an explicit opt-in, so saving a candidate
/// domain never silently adds a reachability probe.
List<CustomUnlockTarget> mergedCustomUnlockTargets({
  required List<CustomUnlockTarget> customUnlockTargets,
  required List<String> customProbeDomains,
}) {
  final Set<String> seenDomains = <String>{
    for (final CustomUnlockTarget t in customUnlockTargets)
      if (customTargetDomain(t) != null) customTargetDomain(t)!,
  };
  final List<CustomUnlockTarget> result =
      List<CustomUnlockTarget>.of(customUnlockTargets);
  for (final String raw in customProbeDomains) {
    final String? domain = normalizeProbeDomain(raw);
    if (domain == null ||
        isPresetProbeDomain(domain) ||
        _builtinSiteDomains.contains(domain) ||
        !seenDomains.add(domain)) {
      continue;
    }
    result.add(CustomUnlockTarget(
      name: domain,
      url: 'https://$domain',
      enabled: false,
    ));
  }
  return result;
}

/// Whether a built-in target's switch is on: default-on targets
/// are on unless in [disabledNames]; opt-in targets are on only
/// when named in [extraEnabledNames].
bool builtinUnlockEnabled(
  UnlockTarget target, {
  required List<String> disabledNames,
  List<String> extraEnabledNames = const <String>[],
}) =>
    target.defaultEnabled
        ? !disabledNames.contains(target.name)
        : extraEnabledNames.contains(target.name);

/// The targets a run should actually probe: built-ins whose
/// switch is on (see [builtinUnlockEnabled]) plus enabled custom
/// targets, de-duplicated by URL (first wins).
List<UnlockTarget> enabledUnlockTargets({
  required List<String> disabledNames,
  required List<CustomUnlockTarget> custom,
  List<String> extraEnabledNames = const <String>[],
}) {
  final Set<String> seenUrls = <String>{};
  final List<UnlockTarget> result = <UnlockTarget>[];
  for (final UnlockTarget t in kUnlockTargets) {
    if (!builtinUnlockEnabled(t,
        disabledNames: disabledNames, extraEnabledNames: extraEnabledNames)) {
      continue;
    }
    if (seenUrls.add(t.url)) result.add(t);
  }
  for (final CustomUnlockTarget c in custom) {
    if (!c.enabled || c.name.isEmpty) continue;
    final String? url = normalizeUnlockUrl(c.url);
    if (url == null) continue;
    if (seenUrls.add(url)) result.add(UnlockTarget(c.name, url));
  }
  return result;
}

// ---------------------------------------------------------------------------
// Full diagnosis (网络诊断页): verdict logic over real measurements
// ---------------------------------------------------------------------------

enum DiagStatus { ok, warn, fail, unknown }

/// What the UI can offer as a one-tap fix for a check. The page
/// maps these to real actions (connect, log center, settings…);
/// [none] means advice text only.
enum DiagFix { none, connect, openLogs, openSettings, importNodes }

class DiagCheck {
  const DiagCheck({
    required this.id,
    required this.title,
    required this.status,
    required this.detail,
    this.fix = DiagFix.none,
    this.fixLabel,
  });

  final String id;
  final String title;
  final DiagStatus status;
  final String detail;
  final DiagFix fix;
  final String? fixLabel;
}

/// Latency / jitter / loss over repeated TCP handshake samples.
/// A null sample is a failed attempt (counts toward loss).
class LatencyStats {
  const LatencyStats({
    required this.samples,
    required this.failures,
    this.avgMs,
    this.minMs,
    this.maxMs,
    this.jitterMs,
  });

  final int samples;
  final int failures;
  final int? avgMs;
  final int? minMs;
  final int? maxMs;

  /// Mean absolute difference between consecutive successful
  /// samples; null with fewer than two successes.
  final int? jitterMs;

  double get lossPercent => samples == 0 ? 0 : failures * 100.0 / samples;

  String get label {
    if (samples == 0) return '未测';
    if (avgMs == null) return '全部失败（$samples 次）';
    final String jitter = jitterMs == null ? '' : ' · 抖动 $jitterMs ms';
    final String loss =
        failures == 0 ? '' : ' · 丢包 ${lossPercent.toStringAsFixed(0)}%';
    return '平均 $avgMs ms（$minMs–$maxMs）$jitter$loss';
  }
}

LatencyStats computeLatencyStats(List<int?> samplesMs) {
  final List<int> ok = samplesMs.whereType<int>().toList();
  if (ok.isEmpty) {
    return LatencyStats(samples: samplesMs.length, failures: samplesMs.length);
  }
  int jitterSum = 0;
  int jitterPairs = 0;
  int? previous;
  for (final int? sample in samplesMs) {
    if (sample == null) {
      previous = null;
      continue;
    }
    if (previous != null) {
      jitterSum += (sample - previous).abs();
      jitterPairs++;
    }
    previous = sample;
  }
  final int sum = ok.fold<int>(0, (int a, int b) => a + b);
  return LatencyStats(
    samples: samplesMs.length,
    failures: samplesMs.length - ok.length,
    avgMs: (sum / ok.length).round(),
    minMs: ok.reduce((int a, int b) => a < b ? a : b),
    maxMs: ok.reduce((int a, int b) => a > b ? a : b),
    jitterMs: jitterPairs == 0 ? null : (jitterSum / jitterPairs).round(),
  );
}

/// Repeated direct TCP handshakes to [host]:[port] for latency /
/// jitter / loss. Labelled 直连握手 by callers — never presented
/// as through-proxy latency. [connector] injectable for tests.
Future<LatencyStats> probeLatency(
  String host,
  int port, {
  int count = 5,
  Duration timeout = const Duration(seconds: 4),
  Future<Socket> Function(String host, int port, {Duration? timeout})?
      connector,

  /// Called after each sample lands (null = failed) so the UI can
  /// draw live latency bars while probing.
  void Function(int? sampleMs)? onSample,
}) async {
  final List<int?> samples = <int?>[];
  for (int i = 0; i < count; i++) {
    final HandshakeResult result = await tcpHandshakeTimed(
      host,
      port,
      timeout: timeout,
      connector: connector,
    );
    final int? sample = result.ok ? result.ms : null;
    samples.add(sample);
    onSample?.call(sample);
  }
  return computeLatencyStats(samples);
}

/// Everything the full diagnosis measured, fed to [buildDiagnosis]
/// so verdicts stay pure and unit-testable. Null fields mean the
/// probe did not run / could not run — verdicts say so honestly.
class DiagnoseInput {
  const DiagnoseInput({
    required this.connected,
    required this.kernelAvailable,
    required this.nodeCount,
    this.mixedListening,
    this.mixedPort = 0,
    this.activeConnections = 0,
    this.importantErrors = 0,
    this.domain = '',
    this.lookup,
    this.latency,
    this.ruleOutbound,
    this.ruleCertain,
    this.directIp,
    this.proxyIp,
    this.directIpError,
    this.proxyIpError,
    this.leakItems,
    this.interfaceCount,
  });

  final bool connected;
  final bool kernelAvailable;
  final int nodeCount;

  /// Null = not probed; false while connected is a real problem.
  final bool? mixedListening;
  final int mixedPort;
  final int activeConnections;
  final int importantErrors;
  final String domain;
  final TimedLookup? lookup;
  final LatencyStats? latency;

  /// Compiled-rule verdict for [domain]: outbound tag + certainty.
  final String? ruleOutbound;
  final bool? ruleCertain;
  final String? directIp;
  final String? proxyIp;
  final String? directIpError;
  final String? proxyIpError;
  final List<LeakItem>? leakItems;
  final int? interfaceCount;
}

/// Turns measurements into ordered checks with problem定位 and a
/// fix entry wherever the app can actually act on it.
List<DiagCheck> buildDiagnosis(DiagnoseInput input) {
  final List<DiagCheck> checks = <DiagCheck>[];

  // Connection / kernel.
  if (!input.kernelAvailable && !input.connected) {
    checks.add(const DiagCheck(
      id: 'kernel',
      title: '连接状态',
      status: DiagStatus.fail,
      detail: '内核未集成或无响应，无法建立连接',
      fix: DiagFix.openLogs,
      fixLabel: '查看日志',
    ));
  } else if (input.connected) {
    checks.add(DiagCheck(
      id: 'kernel',
      title: '连接状态',
      status: DiagStatus.ok,
      detail: '已连接 · 活跃连接 ${input.activeConnections} 条',
    ));
  } else {
    checks.add(const DiagCheck(
      id: 'kernel',
      title: '连接状态',
      status: DiagStatus.warn,
      detail: '当前未连接，以下出口/泄漏结果为本机基线',
      fix: DiagFix.connect,
      fixLabel: '立即连接',
    ));
  }

  // Nodes.
  checks.add(input.nodeCount == 0
      ? const DiagCheck(
          id: 'nodes',
          title: '可用节点',
          status: DiagStatus.fail,
          detail: '暂无节点，代理出口无从选择',
          fix: DiagFix.importNodes,
          fixLabel: '去代理页导入',
        )
      : DiagCheck(
          id: 'nodes',
          title: '可用节点',
          status: DiagStatus.ok,
          detail: '共 ${input.nodeCount} 个节点',
        ));

  // Mixed inbound.
  if (input.mixedPort <= 0) {
    checks.add(const DiagCheck(
      id: 'mixed',
      title: '混合入站',
      status: DiagStatus.warn,
      detail: '混合端口已关闭，出口/泄漏对比与局域网共享不可用',
      fix: DiagFix.openSettings,
      fixLabel: '打开设置',
    ));
  } else if (input.mixedListening == null) {
    checks.add(DiagCheck(
      id: 'mixed',
      title: '混合入站',
      status: DiagStatus.unknown,
      detail: '端口 ${input.mixedPort} 未检测',
    ));
  } else if (input.mixedListening!) {
    checks.add(DiagCheck(
      id: 'mixed',
      title: '混合入站',
      status: DiagStatus.ok,
      detail: '127.0.0.1:${input.mixedPort} 正在监听',
    ));
  } else {
    checks.add(DiagCheck(
      id: 'mixed',
      title: '混合入站',
      status: input.connected ? DiagStatus.fail : DiagStatus.unknown,
      detail: input.connected
          ? '内核运行中但 127.0.0.1:${input.mixedPort} 未监听，内核可能异常'
          : '127.0.0.1:${input.mixedPort} 未监听（未连接时属正常）',
      fix: input.connected ? DiagFix.openLogs : DiagFix.none,
      fixLabel: input.connected ? '查看日志' : null,
    ));
  }

  // DNS.
  final TimedLookup? lookup = input.lookup;
  if (lookup == null) {
    checks.add(const DiagCheck(
      id: 'dns',
      title: 'DNS 解析',
      status: DiagStatus.unknown,
      detail: '未检测',
    ));
  } else if (lookup.ok) {
    checks.add(DiagCheck(
      id: 'dns',
      title: 'DNS 解析',
      status: (lookup.ms ?? 0) > 1000 ? DiagStatus.warn : DiagStatus.ok,
      detail: '${input.domain} → ${lookup.addresses.take(3).join('、')}'
          ' · ${lookup.ms} ms${input.connected ? '（经 TUN）' : ''}',
      fix: (lookup.ms ?? 0) > 1000 ? DiagFix.openSettings : DiagFix.none,
      fixLabel: (lookup.ms ?? 0) > 1000 ? '检查 DNS 设置' : null,
    ));
  } else {
    checks.add(DiagCheck(
      id: 'dns',
      title: 'DNS 解析',
      status: DiagStatus.fail,
      detail: '${input.domain} 解析失败：${lookup.error ?? '未知错误'}',
      fix: DiagFix.openSettings,
      fixLabel: '检查 DNS 设置',
    ));
  }

  // Rule hit for the probe domain.
  if (input.ruleOutbound == null) {
    checks.add(const DiagCheck(
      id: 'rule',
      title: '规则命中',
      status: DiagStatus.unknown,
      detail: '未判定',
    ));
  } else {
    final String where = switch (input.ruleOutbound) {
      'direct' => '直连',
      'reject' => '拦截',
      'hijack-dns' => 'DNS 劫持',
      _ => '代理出口 ${input.ruleOutbound}',
    };
    checks.add(DiagCheck(
      id: 'rule',
      title: '规则命中',
      status: input.ruleCertain == true ? DiagStatus.ok : DiagStatus.warn,
      detail: '${input.domain} 按实际编译规则 → $where'
          '${input.ruleCertain == true ? '' : '（有无法判定规则，为候选结果）'}',
    ));
  }

  // Latency / jitter / loss.
  final LatencyStats? latency = input.latency;
  if (latency == null || latency.samples == 0) {
    checks.add(const DiagCheck(
      id: 'latency',
      title: '延迟与丢包',
      status: DiagStatus.unknown,
      detail: '未检测',
    ));
  } else if (latency.avgMs == null) {
    checks.add(DiagCheck(
      id: 'latency',
      title: '延迟与丢包',
      status: DiagStatus.fail,
      detail: '${input.domain}:443 直连握手 ${latency.label}，目标不可达',
    ));
  } else {
    final bool bad = latency.lossPercent >= 40 ||
        latency.avgMs! > 800 ||
        (latency.jitterMs ?? 0) > 200;
    final bool meh = latency.lossPercent > 0 ||
        latency.avgMs! > 300 ||
        (latency.jitterMs ?? 0) > 80;
    checks.add(DiagCheck(
      id: 'latency',
      title: '延迟与丢包',
      status: bad
          ? DiagStatus.fail
          : meh
              ? DiagStatus.warn
              : DiagStatus.ok,
      detail: '${input.domain}:443 直连握手 ${latency.label}'
          '（不代表经代理延迟）',
    ));
  }

  // Exit IP. Same direction as the home badge / leak panel
  // (compareExitVsDirect): different from the direct baseline
  // is the healthy result, identical is the suspect trace, and
  // a missing side is 部分未测到, never a pass.
  if (!input.connected) {
    checks.add(DiagCheck(
      id: 'exit',
      title: '出口 IP',
      status: input.directIp == null && input.proxyIp == null
          ? DiagStatus.unknown
          : DiagStatus.ok,
      detail: input.directIp == null && input.proxyIp == null
          ? '出口检测失败或未检测（网络不可达/超时）'
          : '当前出口 ${input.directIp ?? input.proxyIp}（未连接基线）',
    ));
  } else {
    switch (
        compareExitVsDirect(exitIp: input.proxyIp, directIp: input.directIp)) {
      case ExitVsDirect.different:
        checks.add(DiagCheck(
          id: 'exit',
          title: '出口 IP',
          status: DiagStatus.ok,
          detail: '经混合端口出口 ${input.proxyIp} 与直连基线 '
              '${input.directIp} 不同，未见直连泄漏迹象（TCP 出口）',
        ));
      case ExitVsDirect.same:
        checks.add(DiagCheck(
          id: 'exit',
          title: '出口 IP',
          status: DiagStatus.warn,
          detail: '经混合端口与不经混合端口出口一致（${input.proxyIp}），'
              '疑似未走代理出口 / 直连泄漏；若分流规则让检测域名直连'
              '则属预期，请结合策略核对',
          fix: DiagFix.openSettings,
          fixLabel: '检查防泄漏设置',
        ));
      case ExitVsDirect.missingExit:
      case ExitVsDirect.missingDirect:
        checks.add(DiagCheck(
          id: 'exit',
          title: '出口 IP',
          status: DiagStatus.unknown,
          detail: '出口部分未测到（经混合端口 ${input.proxyIp ?? '未测到'}'
              '${input.proxyIp == null && input.proxyIpError != null ? '（${input.proxyIpError}）' : ''}，'
              '不经混合端口 ${input.directIp ?? '未测到'}'
              '${input.directIp == null && input.directIpError != null ? '（${input.directIpError}）' : ''}），'
              '无法对比判定。没有直连基线就不能判定是否泄漏，可重试检测',
        ));
      case ExitVsDirect.expectedDirect:
      case ExitVsDirect.expectedBlock:
      case ExitVsDirect.exitDespiteBlock:
        // Unreachable: no direct/block expectation is passed here.
        checks.add(const DiagCheck(
          id: 'exit',
          title: '出口 IP',
          status: DiagStatus.unknown,
          detail: '出口无法判定',
        ));
    }
  }

  // Leak summary (detail lives in 泄漏检测 panel; here one line).
  final List<LeakItem>? leaks = input.leakItems;
  if (leaks == null) {
    checks.add(const DiagCheck(
      id: 'leak',
      title: '泄漏检测',
      status: DiagStatus.unknown,
      detail: '未检测',
    ));
  } else {
    final List<LeakItem> warns =
        leaks.where((LeakItem i) => i.verdict == LeakVerdict.warn).toList();
    // WebRTC here is only a setting state, not a measurement, so
    // it must not turn an otherwise-unmeasured run into "ok"; the
    // EDNS node-resolver item is information only (it observes
    // the node's resolver, not the kernel DNS egress) and is
    // likewise excluded. Any other unmeasured item keeps the
    // summary at unknown （部分未测到） instead of claiming no
    // leak was seen.
    final List<LeakItem> measured = leaks
        .where((LeakItem i) =>
            i.title != 'WebRTC' && i.verdict != LeakVerdict.info)
        .toList();
    final List<LeakItem> unknowns = measured
        .where((LeakItem i) => i.verdict == LeakVerdict.unknown)
        .toList();
    checks.add(DiagCheck(
      id: 'leak',
      title: '泄漏检测',
      status: warns.isNotEmpty
          ? DiagStatus.warn
          : unknowns.isNotEmpty
              ? DiagStatus.unknown
              : DiagStatus.ok,
      detail: warns.isNotEmpty
          ? '注意项：${warns.map((LeakItem i) => i.title).join('、')}'
          : unknowns.isNotEmpty
              ? '已测项未见泄漏迹象，部分未测到，无法判定：'
                  '${unknowns.map((LeakItem i) => i.title).join('、')}'
              : '真实 IP/IPv6 未见泄漏迹象（判定范围：TCP 出口；'
                  '节点解析器为信息项，未判定 DNS 泄漏；WebRTC 为开关状态）',
      fix: warns.isNotEmpty ? DiagFix.openSettings : DiagFix.none,
      fixLabel: warns.isNotEmpty ? '检查防泄漏设置' : null,
    ));
  }

  // Important errors + interfaces.
  checks.add(input.importantErrors > 0
      ? DiagCheck(
          id: 'errors',
          title: '重要错误',
          status: DiagStatus.warn,
          detail: '日志中有 ${input.importantErrors} 类重要错误',
          fix: DiagFix.openLogs,
          fixLabel: '查看日志',
        )
      : const DiagCheck(
          id: 'errors',
          title: '重要错误',
          status: DiagStatus.ok,
          detail: '无重要错误',
        ));
  if (input.interfaceCount != null) {
    checks.add(DiagCheck(
      id: 'interfaces',
      title: '本机网卡',
      status: input.interfaceCount == 0 ? DiagStatus.fail : DiagStatus.ok,
      detail: input.interfaceCount == 0
          ? '系统未返回任何网络接口'
          : '发现 ${input.interfaceCount} 个网络接口',
    ));
  }
  return checks;
}

/// Plain-text report for copy/share: verdicts only, no node
/// credentials or subscription data ever enters it.
String diagnosisReport(List<DiagCheck> checks, {required String header}) {
  final StringBuffer buffer = StringBuffer(header);
  for (final DiagCheck check in checks) {
    final String mark = switch (check.status) {
      DiagStatus.ok => '正常',
      DiagStatus.warn => '注意',
      DiagStatus.fail => '异常',
      DiagStatus.unknown => '未判定',
    };
    buffer.write('\n[$mark] ${check.title}：${check.detail}');
  }
  return buffer.toString();
}
