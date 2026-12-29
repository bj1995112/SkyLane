/// Real network egress detail for the home 网络卡片.
///
/// The app's own package is excluded from the TUN (anti-loop), so
/// a plain request ALWAYS observes the direct egress even while
/// connected. While connected the fetches therefore go through
/// the local mixed inbound ([fetchNetworkSnapshot] proxyPort)
/// authenticated as a `probe-<poolId>` user, which the compiler
/// pins to that exit pool (see core/probe_auth.dart); the
/// default selection measures the default （兜底） pool the same
/// way. A parallel direct fetch records the baseline the leak
/// badge compares against. Disconnected, the snapshot itself is
/// the direct baseline. Nothing here is fabricated: a field the
/// provider did not return stays null and the UI renders 未知 /
/// 未检测到 instead of inventing a value.
///
/// Exit geo resolution ([resolveExitDetail]): ipify first learns
/// the exit IP so a 24h in-memory geo cache keyed by that IP can
/// answer without re-hitting the quota-limited geo providers
/// (shared exit nodes burn their free quota fast and answer
/// 429). On a cache miss ipwho.is starts immediately and
/// FreeIPAPI joins after an 800ms hedge, first geo success wins,
/// ipinfo.io is the last fallback; if ipify itself has not
/// answered within the hedge, the geo race starts anyway as a
/// self-query so a slow ipify cannot stall the card. Every
/// source attempt records a [GeoSourceStatus] (HTTP code /
/// timeout / network / parse) instead of failing silently, and
/// a degraded IP-only result never overwrites cached geo for
/// the same IP.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/local_proxy_client.dart';
import '../core/probe_auth.dart';
import 'net_diagnostics.dart'
    show kEdnsUrl, kPublicIp64Url, kPublicIpUrl, parseEdnsDns, parseIpifyIp;

/// Outcome of one geo / baseline source attempt, surfaced in
/// the card's expanded detail so a 429 / timeout is visible
/// instead of collapsing into a bare 未知地区. Carries only the
/// provider name, HTTP status and a coarse error kind — never
/// the response body or the request URL.
class GeoSourceStatus {
  const GeoSourceStatus({
    required this.source,
    required this.ok,
    this.statusCode,
    this.errorKind,
    this.note,
  });

  final String source;
  final bool ok;
  final int? statusCode;

  /// `timeout` / `network` / `tls` / `parse` / `noGeo` /
  /// `http` (with [statusCode]) when [ok] is false.
  final String? errorKind;

  /// Extra honest qualifier, e.g. a cache hit.
  final String? note;

  String get label {
    if (ok) return note == null ? '成功' : '成功（$note）';
    final String base = switch (errorKind) {
      'timeout' => '超时',
      'network' => '网络错误',
      'tls' => 'TLS 错误',
      'parse' => '响应无法解析',
      'noGeo' => '未返回地区',
      'http' when statusCode == 429 => 'HTTP 429 请求过于频繁（免费额度可能已用尽）',
      'http' => 'HTTP ${statusCode ?? '?'}',
      _ => '查询失败',
    };
    return note == null ? base : '$base（$note）';
  }

  String get displayLine => '$source：$label';
}

class ExitIpDetail {
  const ExitIpDetail({
    required this.ip,
    this.country,
    this.region,
    this.city,
    this.isp,
    this.asn,
    this.timezone,
    this.source = '',
    this.geoFetchedAt,
    this.geoFromCache = false,
    this.sourceStatuses = const <GeoSourceStatus>[],
  });

  final String ip;
  final String? country;
  final String? region;
  final String? city;
  final String? isp;
  final String? asn;
  final String? timezone;
  final String source;

  /// When the geo fields were actually fetched (the original
  /// fetch time when [geoFromCache]), so the card can label
  /// 地区查询于 … instead of implying it is live.
  final DateTime? geoFetchedAt;
  final bool geoFromCache;

  /// Per-source outcomes of the round that produced this
  /// detail (empty for details built outside the resolver).
  final List<GeoSourceStatus> sourceStatuses;

  bool get hasGeo =>
      (country?.isNotEmpty ?? false) ||
      (region?.isNotEmpty ?? false) ||
      (city?.isNotEmpty ?? false);

  ExitIpDetail copyWith({
    String? country,
    String? region,
    String? city,
    String? isp,
    String? asn,
    String? timezone,
    String? source,
    DateTime? geoFetchedAt,
    bool? geoFromCache,
    List<GeoSourceStatus>? sourceStatuses,
  }) {
    return ExitIpDetail(
      ip: ip,
      country: country ?? this.country,
      region: region ?? this.region,
      city: city ?? this.city,
      isp: isp ?? this.isp,
      asn: asn ?? this.asn,
      timezone: timezone ?? this.timezone,
      source: source ?? this.source,
      geoFetchedAt: geoFetchedAt ?? this.geoFetchedAt,
      geoFromCache: geoFromCache ?? this.geoFromCache,
      sourceStatuses: sourceStatuses ?? this.sourceStatuses,
    );
  }

  /// Fill missing geo fields from [other] (same IP) without
  /// touching measured fields this detail already has. Used so
  /// a degraded IP-only round cannot blank out known geo.
  ExitIpDetail mergeGeoFrom(ExitIpDetail other) {
    if (other.ip != ip || hasGeo || !other.hasGeo) return this;
    return copyWith(
      country: other.country,
      region: other.region,
      city: other.city,
      isp: isp ?? other.isp,
      asn: asn ?? other.asn,
      timezone: timezone ?? other.timezone,
      source:
          source.isEmpty || source == 'api.ipify.org' ? other.source : source,
      geoFetchedAt: other.geoFetchedAt,
      geoFromCache: other.geoFromCache,
    );
  }

  /// Address family of [ip] for the IPv4 / IPv6 badge. A
  /// colon means v6; anything else that looks like a dotted
  /// quad is v4; unparseable values stay unlabelled instead
  /// of guessing.
  String? get ipVersion {
    if (ip.contains(':')) return 'IPv6';
    final List<String> parts = ip.split('.');
    if (parts.length == 4 &&
        parts.every((String part) => int.tryParse(part) != null)) {
      return 'IPv4';
    }
    return null;
  }

  String get locationLabel {
    final List<String> parts = <String>[
      if (country != null && country!.isNotEmpty) country!,
      if (region != null && region!.isNotEmpty && region != country) region!,
      if (city != null && city!.isNotEmpty && city != region) city!,
    ];
    return parts.isEmpty ? '未知地区' : parts.join(' · ');
  }
}

class LocalInterfaceInfo {
  const LocalInterfaceInfo({
    required this.name,
    required this.addresses,
  });

  final String name;
  final List<String> addresses;

  /// Best-effort link type from the interface name (Android:
  /// wlan0 = Wi-Fi, rmnet* = mobile data, eth0 = ethernet,
  /// tun* = VPN tunnel).
  String get typeLabel {
    final String n = name.toLowerCase();
    if (n.startsWith('wlan') || n.startsWith('wifi')) return 'Wi-Fi';
    if (n.startsWith('rmnet') || n.startsWith('ccmni') || n.startsWith('pdp')) {
      return '移动数据';
    }
    if (n.startsWith('eth') || n.startsWith('en')) return '有线';
    if (n.startsWith('tun') || n.startsWith('tap') || n.contains('vpn')) {
      return 'VPN 隧道';
    }
    return '其他';
  }
}

/// Direct-egress baseline measured alongside a proxied snapshot
/// (plain requests; own package bypasses the TUN). The leak
/// badge compares the selected pool's measured exit against
/// this: equal IPs mean the probe did not actually leave via
/// the pool.
class DirectBaseline {
  const DirectBaseline({
    this.ip,
    this.ipv6,
    this.dnsResolver,
    this.dnsGeo,
    this.error,
    this.sourceStatuses = const <GeoSourceStatus>[],
  });

  final String? ip;
  final String? ipv6;
  final String? dnsResolver;
  final String? dnsGeo;

  /// Why the direct IPv4 baseline could not be measured
  /// (per-source reasons), null when [ip] was measured. Shown
  /// separately from the exit geo failure so the leak badge
  /// can say 基线没测到是因为… instead of a bare 无法判定.
  final String? error;
  final List<GeoSourceStatus> sourceStatuses;
}

class NetworkSnapshot {
  const NetworkSnapshot({
    this.exit,
    this.ipv6Exit,
    this.dnsResolver,
    this.dnsGeo,
    this.baseline,
    this.interfaces = const <LocalInterfaceInfo>[],
    this.elapsedMs,
    this.fetchedAt,
    this.error,
    this.geoSourceStatuses = const <GeoSourceStatus>[],
  });

  final ExitIpDetail? exit;
  final String? ipv6Exit;
  final String? dnsResolver;
  final String? dnsGeo;

  /// Direct baseline, present only when the snapshot was
  /// measured through the mixed inbound.
  final DirectBaseline? baseline;
  final List<LocalInterfaceInfo> interfaces;
  final int? elapsedMs;
  final DateTime? fetchedAt;
  final String? error;

  /// Geo source outcomes for this round; mirrors
  /// `exit.sourceStatuses` and stays populated even when the
  /// exit itself could not be measured at all.
  final List<GeoSourceStatus> geoSourceStatuses;

  NetworkSnapshot copyWith({
    ExitIpDetail? exit,
    String? error,
    List<GeoSourceStatus>? geoSourceStatuses,
  }) {
    return NetworkSnapshot(
      exit: exit ?? this.exit,
      ipv6Exit: ipv6Exit,
      dnsResolver: dnsResolver,
      dnsGeo: dnsGeo,
      baseline: baseline,
      interfaces: interfaces,
      elapsedMs: elapsedMs,
      fetchedAt: fetchedAt,
      error: error ?? this.error,
      geoSourceStatuses: geoSourceStatuses ?? this.geoSourceStatuses,
    );
  }

  /// Primary local (non-tunnel) interface, if any.
  LocalInterfaceInfo? get primaryInterface {
    for (final LocalInterfaceInfo i in interfaces) {
      if (i.typeLabel != 'VPN 隧道' && i.addresses.isNotEmpty) return i;
    }
    return interfaces.isEmpty ? null : interfaces.first;
  }
}

String? _s(Object? v) {
  final String t = v?.toString().trim() ?? '';
  return t.isEmpty ? null : t;
}

/// ipwho.is response: {success, ip, country, region, city,
/// connection:{asn, org, isp}, timezone:{id}}.
ExitIpDetail? parseIpWho(String body) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map || decoded['success'] == false) return null;
    final String? ip = _s(decoded['ip']);
    if (ip == null) return null;
    final Map<dynamic, dynamic> conn =
        decoded['connection'] is Map ? decoded['connection'] as Map : const {};
    final Map<dynamic, dynamic> tz =
        decoded['timezone'] is Map ? decoded['timezone'] as Map : const {};
    final Object? asnRaw = conn['asn'];
    return ExitIpDetail(
      ip: ip,
      country: _s(decoded['country']),
      region: _s(decoded['region']),
      city: _s(decoded['city']),
      isp: _s(conn['isp']) ?? _s(conn['org']),
      asn: asnRaw == null ? null : 'AS$asnRaw',
      timezone: _s(tz['id']),
      source: 'ipwho.is',
    );
  } catch (_) {
    return null;
  }
}

/// ipinfo.io response: {ip, city, region, country,
/// org: "AS15169 Google LLC", timezone}.
ExitIpDetail? parseIpInfo(String body) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final String? ip = _s(decoded['ip']);
    if (ip == null) return null;
    final String? org = _s(decoded['org']);
    String? asn;
    String? isp = org;
    if (org != null) {
      final RegExpMatch? m = RegExp(r'^(AS\d+)\s+(.*)$').firstMatch(org);
      if (m != null) {
        asn = m.group(1);
        isp = m.group(2);
      }
    }
    return ExitIpDetail(
      ip: ip,
      country: _s(decoded['country']),
      region: _s(decoded['region']),
      city: _s(decoded['city']),
      isp: isp,
      asn: asn,
      timezone: _s(decoded['timezone']),
      source: 'ipinfo.io',
    );
  } catch (_) {
    return null;
  }
}

/// FreeIPAPI free-tier self / by-IP lookup. The free API lives
/// on the `free.` subdomain under `/api/v1/`; the bare
/// `freeipapi.com/api/json/{ip}` form is the paid API and needs
/// a key, so it must not be used here (verified against the
/// provider's API reference). Omitting [ip] resolves the
/// requester's own address, which through the mixed inbound is
/// the measured pool exit.
String freeIpApiUrl([String? ip]) =>
    'https://free.freeipapi.com/api/v1/json${ip == null ? '' : '/$ip'}';

/// FreeIPAPI response: {ipAddress, countryName, regionName,
/// cityName, asn: "13335", asnOrganization, timeZones: [...]}.
/// Location fields are null for private / unknown addresses;
/// that yields an IP-only detail the resolver treats as
/// 未返回地区 rather than a geo success.
ExitIpDetail? parseFreeIpApi(String body) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final String? ip = _s(decoded['ipAddress']);
    if (ip == null) return null;
    final String? asnRaw = _s(decoded['asn']);
    final Object? zones = decoded['timeZones'];
    return ExitIpDetail(
      ip: ip,
      country: _s(decoded['countryName']) ?? _s(decoded['countryCode']),
      region: _s(decoded['regionName']),
      city: _s(decoded['cityName']),
      isp: _s(decoded['asnOrganization']),
      asn: asnRaw == null
          ? null
          : (asnRaw.toUpperCase().startsWith('AS') ? asnRaw : 'AS$asnRaw'),
      timezone: zones is List && zones.isNotEmpty ? _s(zones.first) : null,
      source: 'freeipapi.com',
    );
  } catch (_) {
    return null;
  }
}

/// In-memory geo cache keyed by exit IP, 24h TTL. Memory only
/// on purpose: geo for an IP is stable, but persisting exit
/// IPs to disk is not worth it — a process restart simply
/// re-queries once. Only details that actually carry geo are
/// stored, so a degraded round can never evict a good entry.
class ExitGeoCache {
  ExitGeoCache({this.ttl = const Duration(hours: 24), this.capacity = 64});

  final Duration ttl;
  final int capacity;
  final Map<String, ExitIpDetail> _byIp = <String, ExitIpDetail>{};

  /// Cached geo for [ip] if fetched within [ttl] of [now],
  /// marked as cache-sourced; expired entries are dropped.
  ExitIpDetail? lookup(String ip, DateTime now) {
    final ExitIpDetail? hit = _byIp[ip];
    if (hit == null) return null;
    final DateTime? at = hit.geoFetchedAt;
    if (at == null || now.difference(at) > ttl) {
      _byIp.remove(ip);
      return null;
    }
    return hit.copyWith(geoFromCache: true);
  }

  void store(ExitIpDetail detail, DateTime now) {
    if (!detail.hasGeo) return;
    _byIp.removeWhere((String _, ExitIpDetail v) =>
        v.geoFetchedAt == null || now.difference(v.geoFetchedAt!) > ttl);
    _byIp[detail.ip] = detail.copyWith(
      geoFetchedAt: detail.geoFetchedAt ?? now,
      geoFromCache: false,
      sourceStatuses: const <GeoSourceStatus>[],
    );
    while (_byIp.length > capacity) {
      _byIp.remove(_byIp.keys.first);
    }
  }

  void clear() => _byIp.clear();

  int get length => _byIp.length;
}

/// Process-wide cache shared by exit and baseline resolution
/// (same IP = same geo, whichever path measured it).
final ExitGeoCache exitGeoCache = ExitGeoCache();

/// Raw HTTP outcome for one probe request. [errorKind] is a
/// coarse classification (`timeout` / `network` / `tls`) —
/// exception messages and bodies are deliberately not carried
/// into UI-facing state.
class NetworkHttpResult {
  const NetworkHttpResult({this.statusCode, this.body, this.errorKind});

  final int? statusCode;
  final String? body;
  final String? errorKind;

  bool get isOk => statusCode == 200 && body != null;
}

/// Injectable GET for the resolvers (tests fake it; production
/// binds it to [_httpGet] with the right proxy credentials, so
/// geo requests still leave via the selected pool).
typedef NetworkHttpGet = Future<NetworkHttpResult> Function(
  String url, {
  Duration timeout,
});

Future<NetworkHttpResult> _httpGet(
  String url, {
  Duration timeout = const Duration(seconds: 8),
  int proxyPort = 0,
  String username = kLocalProxyUsername,
  String? password,
}) async {
  final HttpClient client = HttpClient()..connectionTimeout = timeout;
  applyLocalProxy(client,
      port: proxyPort, username: username, password: password);
  try {
    final HttpClientRequest req =
        await client.getUrl(Uri.parse(url)).timeout(timeout);
    req.headers.set(HttpHeaders.userAgentHeader, 'SkyLane');
    final HttpClientResponse resp = await req.close().timeout(timeout);
    final String body =
        await resp.transform(utf8.decoder).join().timeout(timeout);
    return NetworkHttpResult(statusCode: resp.statusCode, body: body);
  } on TimeoutException {
    return const NetworkHttpResult(errorKind: 'timeout');
  } on HandshakeException {
    return const NetworkHttpResult(errorKind: 'tls');
  } on SocketException {
    return const NetworkHttpResult(errorKind: 'network');
  } on HttpException {
    return const NetworkHttpResult(errorKind: 'network');
  } catch (_) {
    return const NetworkHttpResult(errorKind: 'network');
  } finally {
    client.close(force: true);
  }
}

Future<String?> _get(
  String url, {
  Duration timeout = const Duration(seconds: 8),
  int proxyPort = 0,
  String username = kLocalProxyUsername,
  String? password,
}) async {
  final NetworkHttpResult r = await _httpGet(
    url,
    timeout: timeout,
    proxyPort: proxyPort,
    username: username,
    password: password,
  );
  return r.isOk ? r.body : null;
}

class _Attempt {
  const _Attempt(this.status, {this.detail, this.ip});

  final GeoSourceStatus status;
  final ExitIpDetail? detail;
  final String? ip;

  bool get geoOk => detail != null && detail!.hasGeo;
}

/// One source attempt: never throws, always records why it
/// failed. [parse] returning null on a 200 is a parse failure;
/// a parsed detail without geo fields is 未返回地区 (its IP is
/// still kept as a candidate for the degraded result).
Future<_Attempt> _attempt(
  NetworkHttpGet get,
  String source,
  String url,
  ExitIpDetail? Function(String body) parse, {
  required Duration timeout,
}) async {
  NetworkHttpResult r;
  try {
    r = await get(url, timeout: timeout).timeout(timeout);
  } on TimeoutException {
    r = const NetworkHttpResult(errorKind: 'timeout');
  } catch (_) {
    r = const NetworkHttpResult(errorKind: 'network');
  }
  if (!r.isOk) {
    return _Attempt(GeoSourceStatus(
      source: source,
      ok: false,
      statusCode: r.statusCode,
      errorKind: r.errorKind ?? 'http',
    ));
  }
  final ExitIpDetail? detail = parse(r.body!);
  if (detail == null) {
    return _Attempt(
        GeoSourceStatus(source: source, ok: false, errorKind: 'parse'));
  }
  if (!detail.hasGeo) {
    return _Attempt(
      GeoSourceStatus(source: source, ok: false, errorKind: 'noGeo'),
      detail: detail,
      ip: detail.ip,
    );
  }
  return _Attempt(GeoSourceStatus(source: source, ok: true), detail: detail);
}

Future<_Attempt> _attemptIpify(
  NetworkHttpGet get, {
  required Duration timeout,
}) async {
  NetworkHttpResult r;
  try {
    r = await get(kPublicIpUrl, timeout: timeout).timeout(timeout);
  } on TimeoutException {
    r = const NetworkHttpResult(errorKind: 'timeout');
  } catch (_) {
    r = const NetworkHttpResult(errorKind: 'network');
  }
  if (!r.isOk) {
    return _Attempt(GeoSourceStatus(
      source: 'api.ipify.org',
      ok: false,
      statusCode: r.statusCode,
      errorKind: r.errorKind ?? 'http',
    ));
  }
  final String? ip = parseIpifyIp(r.body!);
  if (ip == null) {
    return const _Attempt(GeoSourceStatus(
        source: 'api.ipify.org', ok: false, errorKind: 'parse'));
  }
  return _Attempt(
    const GeoSourceStatus(source: 'api.ipify.org', ok: true),
    ip: ip,
  );
}

const List<String> _sourceOrder = <String>[
  'api.ipify.org',
  'ipwho.is',
  'freeipapi.com',
  'ipinfo.io',
  '本地缓存',
];

List<GeoSourceStatus> _sortedStatuses(List<GeoSourceStatus> statuses) {
  final List<GeoSourceStatus> out = List<GeoSourceStatus>.of(statuses);
  out.sort((GeoSourceStatus a, GeoSourceStatus b) {
    final int ia = _sourceOrder.indexOf(a.source);
    final int ib = _sourceOrder.indexOf(b.source);
    return (ia < 0 ? 99 : ia).compareTo(ib < 0 ? 99 : ib);
  });
  return out;
}

/// ipwho.is immediately, FreeIPAPI after [raceDelay] if ipwho
/// has not produced geo yet (or immediately if ipwho already
/// failed); first geo success wins. Both failing returns a
/// null detail plus both statuses and any IP either source
/// still revealed.
Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses, String? ip})>
    _raceGeoSources(
  NetworkHttpGet get, {
  String? ip,
  required Duration raceDelay,
  required Duration sourceTimeout,
}) {
  final Completer<
          ({ExitIpDetail? detail, List<GeoSourceStatus> statuses, String? ip})>
      done = Completer<
          ({
            ExitIpDetail? detail,
            List<GeoSourceStatus> statuses,
            String? ip
          })>();
  final List<GeoSourceStatus> statuses = <GeoSourceStatus>[];
  String? candidateIp = ip;
  bool whoDone = false;
  bool freeStarted = false;
  bool freeDone = false;
  Timer? hedge;

  void finish(ExitIpDetail? detail) {
    if (done.isCompleted) return;
    hedge?.cancel();
    done.complete((
      detail: detail,
      statuses: _sortedStatuses(statuses),
      ip: detail?.ip ?? candidateIp,
    ));
  }

  void maybeFinish() {
    if (whoDone && freeStarted && freeDone) finish(null);
  }

  void startFree() {
    if (freeStarted || done.isCompleted) return;
    freeStarted = true;
    hedge?.cancel();
    _attempt(get, 'freeipapi.com', freeIpApiUrl(ip), parseFreeIpApi,
            timeout: sourceTimeout)
        .then((_Attempt r) {
      freeDone = true;
      statuses.add(r.status);
      candidateIp ??= r.ip ?? r.detail?.ip;
      if (r.geoOk) {
        finish(r.detail);
      } else {
        maybeFinish();
      }
    });
  }

  hedge = Timer(raceDelay, startFree);
  _attempt(
    get,
    'ipwho.is',
    ip == null ? 'https://ipwho.is/' : 'https://ipwho.is/$ip',
    parseIpWho,
    timeout: sourceTimeout,
  ).then((_Attempt r) {
    whoDone = true;
    statuses.add(r.status);
    candidateIp ??= r.ip ?? r.detail?.ip;
    if (r.geoOk) {
      finish(r.detail);
    } else if (!freeStarted) {
      startFree();
    } else {
      maybeFinish();
    }
  });
  return done.future;
}

/// Resolve the measured exit detail through [get] (bound to
/// the selected pool in production). See the library doc for
/// the ipify → cache → hedged geo race → ipinfo → degraded
/// order. A degraded IP-only detail is returned rather than
/// null whenever any source revealed the IP, with cached geo
/// for that IP merged back in; null only when no source
/// answered at all, in which case [onStatuses] still receives
/// every source's failure reason.
Future<ExitIpDetail?> resolveExitDetail({
  required NetworkHttpGet get,
  ExitGeoCache? cache,
  DateTime Function()? now,
  Duration raceDelay = const Duration(milliseconds: 800),
  Duration sourceTimeout = const Duration(seconds: 5),
  void Function(List<GeoSourceStatus> statuses)? onStatuses,
}) async {
  final ExitGeoCache geoCache = cache ?? exitGeoCache;
  final DateTime Function() clock = now ?? DateTime.now;
  final List<GeoSourceStatus> statuses = <GeoSourceStatus>[];

  ExitIpDetail finish(ExitIpDetail detail) {
    final List<GeoSourceStatus> sorted = _sortedStatuses(statuses);
    onStatuses?.call(sorted);
    return detail.copyWith(sourceStatuses: sorted);
  }

  ExitIpDetail finishGeo(ExitIpDetail detail) {
    final ExitIpDetail stamped = detail.copyWith(
      geoFetchedAt: clock(),
      geoFromCache: false,
    );
    geoCache.store(stamped, clock());
    return finish(stamped);
  }

  // ipinfo.io last fallback, then degraded / cached merge.
  Future<ExitIpDetail?> fallbackAndDegrade(String? knownIp) async {
    final _Attempt info = await _attempt(
      get,
      'ipinfo.io',
      knownIp == null
          ? 'https://ipinfo.io/json'
          : 'https://ipinfo.io/$knownIp/json',
      parseIpInfo,
      timeout: sourceTimeout,
    );
    statuses.add(info.status);
    if (info.geoOk) return finishGeo(info.detail!);
    final String? ip = knownIp ?? info.ip ?? info.detail?.ip;
    if (ip == null) {
      onStatuses?.call(_sortedStatuses(statuses));
      return null;
    }
    final ExitIpDetail degraded = ExitIpDetail(ip: ip, source: 'api.ipify.org');
    final ExitIpDetail? cached = geoCache.lookup(ip, clock());
    if (cached != null) {
      statuses.add(const GeoSourceStatus(
        source: '本地缓存',
        ok: true,
        note: '本轮查询失败，沿用 24 小时内缓存地区',
      ));
      return finish(degraded.mergeGeoFrom(cached));
    }
    return finish(degraded);
  }

  Future<ExitIpDetail?> geoRaceThenFallback(String? ip) async {
    final ({
      ExitIpDetail? detail,
      List<GeoSourceStatus> statuses,
      String? ip
    }) race = await _raceGeoSources(
      get,
      ip: ip,
      raceDelay: raceDelay,
      sourceTimeout: sourceTimeout,
    );
    statuses.addAll(race.statuses);
    if (race.detail != null) return finishGeo(race.detail!);
    return fallbackAndDegrade(race.ip);
  }

  final Future<_Attempt> ipifyFuture =
      _attemptIpify(get, timeout: sourceTimeout);
  // Hedge: if ipify has not answered within raceDelay, start
  // the geo race as a self-query instead of serialising
  // behind a slow ipify; a late ipify cache hit still wins
  // over waiting for geo.
  final _Attempt? ipifyEarly = await Future.any<_Attempt?>(<Future<_Attempt?>>[
    ipifyFuture,
    Future<_Attempt?>.delayed(raceDelay, () => null),
  ]);
  if (ipifyEarly != null) {
    statuses.add(ipifyEarly.status);
    final String? ip = ipifyEarly.ip;
    if (ip != null) {
      final ExitIpDetail? cached = geoCache.lookup(ip, clock());
      if (cached != null) {
        statuses.add(const GeoSourceStatus(
          source: '本地缓存',
          ok: true,
          note: '命中 24 小时内缓存，未重复查询地区',
        ));
        return finish(cached);
      }
      return geoRaceThenFallback(ip);
    }
    return geoRaceThenFallback(null);
  }

  // Slow ipify: geo race (self-query) runs concurrently.
  final Completer<ExitIpDetail?> done = Completer<ExitIpDetail?>();
  bool ipifyDone = false;
  bool geoDone = false;
  String? knownIp;
  ExitIpDetail? geoDetail;
  String? raceIp;

  Future<void> settle() async {
    if (done.isCompleted || !ipifyDone || !geoDone) return;
    if (geoDetail != null) {
      done.complete(finishGeo(geoDetail!));
    } else {
      done.complete(await fallbackAndDegrade(knownIp ?? raceIp));
    }
  }

  Future<void> geoRaceCapture() async {
    final ({
      ExitIpDetail? detail,
      List<GeoSourceStatus> statuses,
      String? ip
    }) race = await _raceGeoSources(
      get,
      raceDelay: raceDelay,
      sourceTimeout: sourceTimeout,
    );
    statuses.addAll(race.statuses);
    geoDetail = race.detail;
    raceIp = race.ip;
    geoDone = true;
    if (geoDetail != null && !done.isCompleted) {
      // Geo answered first; do not wait on the slow ipify.
      done.complete(finishGeo(geoDetail!));
      return;
    }
    await settle();
  }

  unawaited(geoRaceCapture());
  unawaited(ipifyFuture.then((_Attempt r) async {
    ipifyDone = true;
    statuses.add(r.status);
    knownIp = r.ip;
    if (knownIp != null && !done.isCompleted) {
      final ExitIpDetail? cached = geoCache.lookup(knownIp!, clock());
      if (cached != null) {
        statuses.add(const GeoSourceStatus(
          source: '本地缓存',
          ok: true,
          note: '命中 24 小时内缓存，未重复查询地区',
        ));
        done.complete(finish(cached));
        return;
      }
    }
    await settle();
  }));
  return done.future;
}

/// Direct baseline in parallel with the proxied probes. Plain
/// requests observe the real direct egress because the app's
/// own package is excluded from the TUN. The IPv4 baseline is
/// multi-source: ipify first, then ipwho.is / FreeIPAPI
/// self-queries, with per-source failure reasons kept on the
/// result instead of a silent null.
Future<DirectBaseline> resolveDirectBaseline({
  required NetworkHttpGet get,
  ExitGeoCache? cache,
  DateTime Function()? now,
  Duration sourceTimeout = const Duration(seconds: 5),
}) async {
  final ExitGeoCache geoCache = cache ?? exitGeoCache;
  final DateTime Function() clock = now ?? DateTime.now;
  final List<Object?> parallel = await Future.wait<Object?>(<Future<Object?>>[
    _attemptIpify(get, timeout: sourceTimeout),
    get(kPublicIp64Url, timeout: sourceTimeout)
        .then((NetworkHttpResult r) => r.isOk ? r.body : null)
        .catchError((Object _) => null),
    get(kEdnsUrl, timeout: sourceTimeout)
        .then((NetworkHttpResult r) => r.isOk ? r.body : null)
        .catchError((Object _) => null),
  ]);
  final _Attempt ipify = parallel[0] as _Attempt;
  final List<GeoSourceStatus> statuses = <GeoSourceStatus>[ipify.status];
  String? ip = ipify.ip;
  if (ip == null) {
    // Hedged race rather than serial fallback: the snapshot
    // waits on the baseline, so two serial 5s timeouts would
    // stall the whole card.
    final ({
      ExitIpDetail? detail,
      List<GeoSourceStatus> statuses,
      String? ip
    }) race = await _raceGeoSources(
      get,
      raceDelay: const Duration(milliseconds: 800),
      sourceTimeout: sourceTimeout,
    );
    statuses.addAll(race.statuses);
    ip = race.ip;
    final ExitIpDetail? detail = race.detail;
    if (detail != null && detail.hasGeo) {
      // Same IP = same geo; a baseline geo success can serve
      // a later exit lookup for this address too.
      geoCache.store(detail.copyWith(geoFetchedAt: clock()), clock());
    }
  }
  final String? v6Body = parallel[1] as String?;
  final String? v6 = v6Body == null ? null : parseIpifyIp(v6Body);
  final String? ednsBody = parallel[2] as String?;
  final ({String ip, String geo})? edns =
      ednsBody == null ? null : parseEdnsDns(ednsBody);
  final List<GeoSourceStatus> sorted = _sortedStatuses(statuses);
  return DirectBaseline(
    ip: ip,
    ipv6: (v6 != null && v6.contains(':')) ? v6 : null,
    dnsResolver: edns?.ip,
    dnsGeo: (edns != null && edns.geo.isNotEmpty) ? edns.geo : null,
    error: ip == null
        ? sorted.map((GeoSourceStatus s) => s.displayLine).join('；')
        : null,
    sourceStatuses: sorted,
  );
}

Future<DirectBaseline> _fetchBaseline() {
  return resolveDirectBaseline(
    get: (String url, {Duration timeout = const Duration(seconds: 5)}) =>
        _httpGet(url, timeout: timeout),
  );
}

Future<List<LocalInterfaceInfo>> _localInterfaces() async {
  try {
    final List<NetworkInterface> ifaces = await NetworkInterface.list(
      includeLoopback: false,
      includeLinkLocal: false,
    );
    return <LocalInterfaceInfo>[
      for (final NetworkInterface i in ifaces)
        if (i.addresses.isNotEmpty)
          LocalInterfaceInfo(
            name: i.name,
            addresses: <String>[
              for (final InternetAddress a in i.addresses) a.address,
            ],
          ),
    ];
  } catch (_) {
    return const <LocalInterfaceInfo>[];
  }
}

/// One full snapshot: exit detail + IPv6 exit + DNS resolver
/// egress + local interfaces, fetched in parallel. [proxyPort]
/// > 0 routes the egress probes through the local mixed inbound
/// (required while connected: own package bypasses the TUN),
/// authenticated as [username]: a `probe-<poolId>` user measures
/// that pool, [kProbeDirectUsername] measures direct through
/// the kernel, and the default local user follows normal policy
/// routing. A direct baseline is fetched alongside for the leak
/// badge. [password] defaults to the current random local
/// credential; it only differs in the LAN-shares-mixed-port
/// configuration, where the caller passes the LAN credentials
/// and per-pool probing is off.
Future<NetworkSnapshot> fetchNetworkSnapshot({
  int proxyPort = 0,
  String username = kLocalProxyUsername,
  String? password,
}) async {
  final Stopwatch watch = Stopwatch()..start();
  Future<String?> proxied(String url) =>
      _get(url, proxyPort: proxyPort, username: username, password: password);
  List<GeoSourceStatus> geoStatuses = const <GeoSourceStatus>[];
  final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
    resolveExitDetail(
      get: (String url, {Duration timeout = const Duration(seconds: 5)}) =>
          _httpGet(
        url,
        timeout: timeout,
        proxyPort: proxyPort,
        username: username,
        password: password,
      ),
      onStatuses: (List<GeoSourceStatus> s) => geoStatuses = s,
    ),
    proxied(kPublicIp64Url),
    proxied(kEdnsUrl),
    _localInterfaces(),
    if (proxyPort > 0) _fetchBaseline(),
  ]);
  watch.stop();
  final ExitIpDetail? exit = results[0] as ExitIpDetail?;
  final String? v6Body = results[1] as String?;
  final String? v6 = v6Body == null ? null : parseIpifyIp(v6Body);
  final String? ednsBody = results[2] as String?;
  final ({String ip, String geo})? edns =
      ednsBody == null ? null : parseEdnsDns(ednsBody);
  return NetworkSnapshot(
    exit: exit,
    ipv6Exit: (v6 != null && v6.contains(':')) ? v6 : null,
    dnsResolver: edns?.ip,
    dnsGeo: (edns != null && edns.geo.isNotEmpty) ? edns.geo : null,
    baseline: proxyPort > 0 ? results[4] as DirectBaseline : null,
    interfaces: results[3] as List<LocalInterfaceInfo>,
    elapsedMs: watch.elapsedMilliseconds,
    fetchedAt: DateTime.now(),
    error: exit == null
        ? '出口 IP 检测失败：'
            '${geoStatuses.where((GeoSourceStatus s) => !s.ok).map((GeoSourceStatus s) => s.displayLine).join('；')}'
        : null,
    geoSourceStatuses: geoStatuses,
  );
}

// ---------------------------------------------------------------------------
// Leak badge assessment
// ---------------------------------------------------------------------------

enum LeakBadgeLevel {
  /// Measured exit differs from the direct baseline and no
  /// suspect trace was found. Wording stays 未见…迹象: one probe
  /// cannot prove the absence of leaks.
  ok,

  /// A suspect trace （疑似）: exit equals the direct baseline,
  /// DNS resolver equals the direct one, IPv6 egress equals the
  /// direct one, or DNS region disagrees with the exit region.
  suspect,

  /// Not enough measured data to judge （无法判定）.
  unknown,

  /// The selected exit is expected to be direct (final-direct
  /// scene, DIRECT member picked): matching the baseline is
  /// the design, not a leak.
  expectedDirect,
}

class LeakFinding {
  const LeakFinding(this.detail, {this.suspect = false, this.strong = false});

  final String detail;

  /// Counts toward a suspect badge.
  final bool suspect;

  /// Strong trace (exact IP equality with the baseline) vs a
  /// soft one (DNS region disagreement, which has innocent
  /// explanations). Decides the badge headline.
  final bool strong;
}

class LeakAssessment {
  const LeakAssessment({
    required this.level,
    required this.headline,
    this.findings = const <LeakFinding>[],
  });

  final LeakBadgeLevel level;
  final String headline;
  final List<LeakFinding> findings;
}

/// ISO code -> English country name for the exits ipinfo.io
/// reports by code, so they can be compared with the EDNS geo
/// label ("City, Country"). Codes outside the table simply do
/// not take part in the region comparison instead of guessing.
const Map<String, String> _countryNames = <String, String>{
  'CN': 'China',
  'HK': 'Hong Kong',
  'TW': 'Taiwan',
  'JP': 'Japan',
  'KR': 'South Korea',
  'SG': 'Singapore',
  'US': 'United States',
  'GB': 'United Kingdom',
  'DE': 'Germany',
  'FR': 'France',
  'NL': 'Netherlands',
  'CH': 'Switzerland',
  'SE': 'Sweden',
  'NO': 'Norway',
  'FI': 'Finland',
  'DK': 'Denmark',
  'PL': 'Poland',
  'ES': 'Spain',
  'IT': 'Italy',
  'PT': 'Portugal',
  'IE': 'Ireland',
  'AT': 'Austria',
  'BE': 'Belgium',
  'CZ': 'Czechia',
  'RO': 'Romania',
  'HU': 'Hungary',
  'GR': 'Greece',
  'TR': 'Turkey',
  'RU': 'Russia',
  'UA': 'Ukraine',
  'CA': 'Canada',
  'MX': 'Mexico',
  'BR': 'Brazil',
  'AR': 'Argentina',
  'CL': 'Chile',
  'AU': 'Australia',
  'NZ': 'New Zealand',
  'IN': 'India',
  'ID': 'Indonesia',
  'MY': 'Malaysia',
  'TH': 'Thailand',
  'VN': 'Vietnam',
  'PH': 'Philippines',
  'AE': 'United Arab Emirates',
  'SA': 'Saudi Arabia',
  'IL': 'Israel',
  'ZA': 'South Africa',
  'EG': 'Egypt',
  'NG': 'Nigeria',
  'KE': 'Kenya',
  'IS': 'Iceland',
  'LU': 'Luxembourg',
  'EE': 'Estonia',
  'LV': 'Latvia',
  'LT': 'Lithuania',
  'SK': 'Slovakia',
  'SI': 'Slovenia',
  'HR': 'Croatia',
  'BG': 'Bulgaria',
  'RS': 'Serbia',
};

String? _countryNameOf(String? country) {
  final String c = country?.trim() ?? '';
  if (c.isEmpty) return null;
  if (c.length == 2) return _countryNames[c.toUpperCase()];
  return c;
}

/// Country part of an EDNS geo label ("Frankfurt, Germany" ->
/// "Germany"; a bare "Germany" stays as is).
String? _dnsCountryOf(String? geo) {
  final String g = geo?.trim() ?? '';
  if (g.isEmpty) return null;
  final String last = g.split(',').last.trim();
  return last.isEmpty ? null : last;
}

/// Pure leak-badge verdict over one measured snapshot plus its
/// direct baseline. [expectsDirect] is the caller's knowledge
/// that the selected exit is meant to be direct; [ipv6Mode] is
/// the settings three-state (`tunnel` / `block` / `direct`) so
/// a by-design direct IPv6 is not flagged as 裸奔.
///
/// Honesty constraints baked into the wording: exact-IP matches
/// are 疑似 (the probe could in principle be answered by a node
/// sharing the address), the DNS resolver observed is the
/// kernel DNS egress — not the selected pool node's resolver —
/// so a region disagreement is only a soft trace, and a clean
/// result is 未见泄漏迹象， never a guarantee.
LeakAssessment assessExitLeak({
  required bool connected,
  required bool expectsDirect,
  required NetworkSnapshot snapshot,
  String ipv6Mode = 'tunnel',
}) {
  if (!connected) {
    return const LeakAssessment(
      level: LeakBadgeLevel.unknown,
      headline: '未连接 · 直连基线',
    );
  }
  final ExitIpDetail? exit = snapshot.exit;
  if (exit == null) {
    return const LeakAssessment(
      level: LeakBadgeLevel.unknown,
      headline: '泄漏判定：出口未测到，无法判定',
    );
  }
  final DirectBaseline? baseline = snapshot.baseline;
  final List<LeakFinding> findings = <LeakFinding>[];
  bool exitCompared = false;

  if (expectsDirect) {
    findings.add(const LeakFinding('当前选择预计直连，出口与直连基线一致属预期'));
  } else {
    final String? baselineIp =
        exit.ip.contains(':') ? baseline?.ipv6 : baseline?.ip;
    if (baselineIp == null) {
      final String? reason = baseline?.error;
      findings.add(LeakFinding(
        reason == null || reason.isEmpty
            ? '直连基线未测到，无法对比出口是否泄漏'
            : '直连基线未测到（$reason），无法对比出口是否泄漏，可点重试刷新',
      ));
    } else {
      exitCompared = true;
      if (exit.ip == baselineIp) {
        findings.add(LeakFinding(
          '出口与直连基线一致（${exit.ip}），疑似未走所选出口池',
          suspect: true,
          strong: true,
        ));
      } else {
        findings.add(const LeakFinding('出口与直连基线不同'));
      }
    }

    // DNS resolver egress: exact match with the direct resolver
    // is a strong trace; region disagreement with the exit is
    // soft, because the observed resolver is the kernel DNS
    // egress (detouring via the default pool), which may
    // legitimately sit in another country than the selected
    // pool's node.
    if (snapshot.dnsResolver != null &&
        baseline?.dnsResolver != null &&
        snapshot.dnsResolver == baseline!.dnsResolver) {
      findings.add(LeakFinding(
        'DNS 解析器出口与直连一致（${snapshot.dnsResolver}），疑似 DNS 直连泄漏',
        suspect: true,
        strong: true,
      ));
    } else {
      final String? dnsCountry = _dnsCountryOf(snapshot.dnsGeo);
      final String? exitCountry = _countryNameOf(exit.country);
      if (dnsCountry != null &&
          exitCountry != null &&
          dnsCountry.toLowerCase() != exitCountry.toLowerCase()) {
        findings.add(LeakFinding(
          'DNS 解析器地区（$dnsCountry）与出口地区（$exitCountry）不一致，'
          '疑似 DNS 未随所选出口（解析器为内核 DNS 出口，本就可能与该池不同）',
          suspect: true,
        ));
      } else if (snapshot.dnsResolver != null) {
        findings.add(const LeakFinding('DNS 解析器出口未见直连迹象'));
      }
    }

    // IPv6: egress identical to the direct baseline means v6
    // bypassed the selected pool （裸奔）; by-design direct mode
    // is expected, block mode is reported without a verdict
    // (a pool node may still dial v6 destinations).
    if (ipv6Mode == 'direct') {
      findings.add(const LeakFinding('IPv6 按设置直连，v6 出口为直连属预期'));
    } else if (baseline?.ipv6 != null && snapshot.ipv6Exit == baseline!.ipv6) {
      findings.add(LeakFinding(
        'IPv6 出口与直连基线一致（${snapshot.ipv6Exit}），疑似 IPv6 裸奔绕过出口池',
        suspect: true,
        strong: true,
      ));
    } else if (snapshot.ipv6Exit != null) {
      findings.add(const LeakFinding('IPv6 出口经所选出口，未与直连基线一致'));
    } else if (baseline?.ipv6 != null) {
      findings.add(const LeakFinding(
        '直连有 IPv6，所选出口未测到 IPv6 出口（节点可能不支持 IPv6）',
      ));
    }
  }

  if (expectsDirect) {
    return LeakAssessment(
      level: LeakBadgeLevel.expectedDirect,
      headline: '预计直连 · 非泄漏',
      findings: findings,
    );
  }
  final bool strong = findings.any((LeakFinding f) => f.strong);
  final bool suspect = findings.any((LeakFinding f) => f.suspect);
  if (strong) {
    return LeakAssessment(
      level: LeakBadgeLevel.suspect,
      headline: '疑似泄漏',
      findings: findings,
    );
  }
  if (suspect) {
    return LeakAssessment(
      level: LeakBadgeLevel.suspect,
      headline: '疑似 DNS 地区不一致',
      findings: findings,
    );
  }
  if (!exitCompared) {
    return LeakAssessment(
      level: LeakBadgeLevel.unknown,
      headline: '泄漏判定：基线不足，无法判定',
      findings: findings,
    );
  }
  return LeakAssessment(
    level: LeakBadgeLevel.ok,
    headline: '未见泄漏迹象',
    findings: findings,
  );
}
