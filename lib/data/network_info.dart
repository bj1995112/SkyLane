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
/// the exit IP so a geo cache keyed by that IP (persisted to
/// disk, see [ExitGeoCache]) can answer without re-hitting the
/// quota-limited geo providers (shared exit nodes burn their
/// free quota fast and answer 429). Cache TTL is quality-graded:
/// a complete result (city, or ASN + ISP) is kept 7 days, while
/// a country-level provisional result is kept only 3 hours so a
/// later refresh retries for a fuller answer instead of showing
/// 未知城市/运营商 for a week. On a cache miss the geo sources
/// race in a fixed order — geojs.io → ipquery.io →
/// freeipapi.com → country.is → ipwho.is → cloudflare.com —
/// GeoJS first (no key, no published rate limit,
/// country/city/ASN/timezone in one answer), then the other
/// minute-rate-limited sources (country.is sits behind
/// freeipapi: it shares GeoJS's MaxMind data, so it is not an
/// independent redundancy), the daily-quota ipwho.is behind
/// them, and a country-only Cloudflare trace last. (ipinfo.io
/// was removed: it overlaps ipwho.is, burns a shared daily
/// quota, and misreports country codes.) Only the minute-tier
/// sources hedge (800ms stagger / immediate auto-switch on
/// failure); the daily-quota source and the trace start only
/// once every earlier source has actually failed, so a merely
/// slow minute-tier source never burns daily quota. The first
/// geo success wins: no new source starts after that, and a
/// late loser's result is discarded whole (no cache write, no
/// cooldown) instead of taxing quota for nothing. Concurrent
/// resolutions for the same requester are single-flight merged
/// into one round. A source that answered 429 is cooled down
/// per requester bucket (exit IP, exit self-query, and the
/// direct baseline are separate buckets, so they cannot cool
/// each other) for a per-source duration — ~20 minutes for
/// minute-tier sources, 18 hours for the daily-quota source,
/// honouring a capped `Retry-After` when sent — and skipped
/// (status `cooldown`) meanwhile. If ipify itself has not
/// answered within the hedge, the geo race starts anyway as a
/// self-query so a slow ipify cannot stall the card. Every
/// source attempt records a [GeoSourceStatus] (HTTP code /
/// timeout / network / parse / cooldown / mismatch) instead of
/// failing silently, and a degraded IP-only (or provisional)
/// result never overwrites a known complete geo for the same IP.
///
/// The direct baseline ([resolveDirectBaseline]) is IP-only by
/// design: ipify → GeoJS IP-only → Cloudflare trace, serially,
/// so the real address is exposed to as few providers as
/// possible and no baseline geo is fetched or cached (nothing
/// in the leak badge needs a baseline country — it compares
/// IPs, DNS resolver and IPv6). A successful baseline is cached
/// in memory for 5 minutes.
///
/// The IPv6 exit gets the same treatment ([resolveIpv6ExitDetail]):
/// the IPv6-only probe learns the address, then its region is
/// resolved through the same cache → hedged multi-source race
/// (bucketed by that IPv6 address) via the by-IP endpoints,
/// still through the selected pool — never direct, and never
/// borrowed from the IPv4 exit's region. A failed IPv6 geo
/// round returns the IP-only detail with per-source statuses
/// so the card can say 地区查询失败，可刷新重试 honestly.
///
/// Privacy: exit-IP queries are NEVER made over a direct
/// connection (that would leak the exit IP to the provider
/// from the real address and measure the wrong egress); every
/// exit lookup goes through the injected `get`, which
/// production binds to the selected pool. Only the direct
/// baseline self-queries directly, by design. Cloudflare's
/// trace is self-query only, so its country is adopted only
/// when its reported IP matches the known exit IP (or the exit
/// IP is still unknown); a mismatch is rejected, never
/// attributed to the current exit.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/local_proxy_client.dart';
import '../core/probe_auth.dart';
import 'geo_names_zh.dart';
import 'net_diagnostics.dart'
    show
        ExitVsDirect,
        compareExitVsDirect,
        kEdnsUrl,
        kPublicIp6Urls,
        kPublicIpUrl,
        parseEdnsDns,
        parseIpifyIp;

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
  /// `cooldown` (429 冷却中，已跳过） / `mismatch` (self-query
  /// answered for a different IP) / `http` (with [statusCode])
  /// when [ok] is false.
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
      'cooldown' => '429 冷却中，已跳过',
      'mismatch' => '出口 IP 不一致，已拒绝采用',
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
    this.countryCode,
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

  /// Provider's raw country text (English name, or a bare code
  /// from code-only sources). Never localised in storage:
  /// display mapping lives in geo_names_zh.dart so a language
  /// switch re-renders the same cached result.
  final String? country;

  /// ISO 3166-1 alpha-2 country code when the source reported
  /// one (GeoJS / ipquery `country_code`, freeipapi
  /// `countryCode`, ipwho `country_code`, country.is `country`,
  /// Cloudflare `loc`). Persisted with the geo cache; old cache
  /// entries without it resolve via the English [country] name.
  final String? countryCode;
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
      (countryCode?.isNotEmpty ?? false) ||
      (region?.isNotEmpty ?? false) ||
      (city?.isNotEmpty ?? false);

  /// Complete geo (city known, or ASN + ISP both known) earns
  /// the 7-day cache TTL; anything less (typically country-only
  /// from GeoJS / country.is / Cloudflare trace) is provisional
  /// and only cached for 3 hours so a fuller source gets retried
  /// instead of 未知城市/运营商 sticking for a week.
  bool get isCompleteGeo =>
      (city?.isNotEmpty ?? false) ||
      ((asn?.isNotEmpty ?? false) && (isp?.isNotEmpty ?? false));

  ExitIpDetail copyWith({
    String? ip,
    String? country,
    String? countryCode,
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
      ip: ip ?? this.ip,
      country: country ?? this.country,
      countryCode: countryCode ?? this.countryCode,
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
      countryCode: other.countryCode,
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

  /// Raw (English) location line, as providers reported it.
  String get locationLabel => locationLabelFor(chinese: false);

  /// Location line in the UI language: Chinese UI maps country
  /// (by [countryCode], falling back to the English name for
  /// old cache entries) and common region/city names to
  /// Chinese; English UI keeps the provider text. Unlisted
  /// places stay verbatim in both.
  String locationLabelFor({required bool chinese}) => geoLocationLabel(
        country: country,
        countryCode: countryCode,
        region: region,
        city: city,
        chinese: chinese,
        unknownLabel: chinese ? '未知地区' : 'Unknown region',
      );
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
    this.ipv6ExitDetail,
    this.dnsResolver,
    this.dnsGeo,
    this.baseline,
    this.interfaces = const <LocalInterfaceInfo>[],
    this.elapsedMs,
    this.fetchedAt,
    this.error,
    this.geoSourceStatuses = const <GeoSourceStatus>[],
    this.ipv6GeoSourceStatuses = const <GeoSourceStatus>[],
  });

  final ExitIpDetail? exit;
  final String? ipv6Exit;

  /// IPv6 exit with its own measured region (same geo race /
  /// cache as the main exit, keyed by the IPv6 address). Null
  /// when no IPv6 exit was measured — or in snapshots built
  /// before the IPv6 geo query existed, where [ipv6Exit] alone
  /// honestly means 地区未查询. A non-null detail without geo
  /// means the query ran and failed (see
  /// [ipv6GeoSourceStatuses]); it never borrows the IPv4
  /// exit's region.
  final ExitIpDetail? ipv6ExitDetail;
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

  /// Geo source outcomes for the IPv6 exit's region round.
  final List<GeoSourceStatus> ipv6GeoSourceStatuses;

  NetworkSnapshot copyWith({
    ExitIpDetail? exit,
    ExitIpDetail? ipv6ExitDetail,
    String? error,
    List<GeoSourceStatus>? geoSourceStatuses,
    List<GeoSourceStatus>? ipv6GeoSourceStatuses,
  }) {
    return NetworkSnapshot(
      exit: exit ?? this.exit,
      ipv6Exit: ipv6Exit,
      ipv6ExitDetail: ipv6ExitDetail ?? this.ipv6ExitDetail,
      dnsResolver: dnsResolver,
      dnsGeo: dnsGeo,
      baseline: baseline,
      interfaces: interfaces,
      elapsedMs: elapsedMs,
      fetchedAt: fetchedAt,
      error: error ?? this.error,
      geoSourceStatuses: geoSourceStatuses ?? this.geoSourceStatuses,
      ipv6GeoSourceStatuses:
          ipv6GeoSourceStatuses ?? this.ipv6GeoSourceStatuses,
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

/// Path-segment form of an IP for by-IP geo endpoints. IPv4
/// passes through unchanged; an IPv6 address's colons are
/// percent-encoded (`2001%3Adb8%3A%3A1`) so every provider
/// receives one unambiguous path segment (GeoJS
/// `get.geojs.io/v1/ip/geo/{ip}.json` included) instead of a
/// raw-colon form some routers misparse.
String _ipPath(String ip) => Uri.encodeComponent(ip);

String? _s(Object? v) {
  final String t = v?.toString().trim() ?? '';
  return t.isEmpty ? null : t;
}

/// Normalise an ASN from any provider shape (2516, "2516",
/// "AS2516") to the `AS2516` label; null when absent.
String? _asnLabel(Object? v) {
  final String? t = _s(v);
  if (t == null) return null;
  return t.toUpperCase().startsWith('AS') ? 'AS${t.substring(2)}' : 'AS$t';
}

/// ipwho.is response: {success, ip, country, country_code,
/// region, city, connection:{asn, org, isp}, timezone:{id}}.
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
      countryCode: normalizeCountryCode(
          _s(decoded['country_code']) ?? _s(decoded['countryCode'])),
      region: _s(decoded['region']),
      city: _s(decoded['city']),
      isp: _s(conn['isp']) ?? _s(conn['org']),
      asn: _asnLabel(asnRaw),
      timezone: _s(tz['id']),
      source: 'ipwho.is',
    );
  } catch (_) {
    return null;
  }
}

/// ipinfo.io response: {ip, city, region, country,
/// org: "AS15169 Google LLC", timezone}. No longer queried by
/// the geo race (overlaps ipwho.is, shared daily quota burns
/// fast, country codes misreported); the parser is retained
/// only for API compatibility with existing callers/tests.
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
      countryCode: normalizeCountryCode(_s(decoded['country'])),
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
    'https://free.freeipapi.com/api/v1/json${ip == null ? '' : '/${_ipPath(ip)}'}';

/// FreeIPAPI response: {ipAddress, countryName, countryCode,
/// regionName, cityName, asn: "13335", asnOrganization,
/// timeZones: [...]}.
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
      countryCode: normalizeCountryCode(_s(decoded['countryCode'])),
      region: _s(decoded['regionName']),
      city: _s(decoded['cityName']),
      isp: _s(decoded['asnOrganization']),
      asn: _asnLabel(asnRaw),
      timezone: zones is List && zones.isNotEmpty ? _s(zones.first) : null,
      source: 'freeipapi.com',
    );
  } catch (_) {
    return null;
  }
}

/// GeoJS lookup URL. Omitting [ip] self-queries the
/// requester (through the mixed inbound that is the pool
/// exit) on the IPv4-only host, so a dual-stack exit cannot
/// answer with its IPv6 address for this IPv4 card; with
/// [ip] it looks that address up — still sent through the
/// pool, never direct (see library doc).
String geoJsUrl([String? ip]) => ip == null
    ? 'https://ipv4.geojs.io/v1/ip/geo.json'
    : 'https://get.geojs.io/v1/ip/geo/${_ipPath(ip)}.json';

/// GeoJS IP-only self-query (no geo fields requested): the
/// direct baseline's second source, so the real address is
/// never sent to a geo provider just to learn the baseline IP.
const String geoJsIpOnlyUrl = 'https://ipv4.geojs.io/v1/ip.json';

/// GeoJS response: {ip, country, country_code, region, city,
/// timezone, asn: 15169, organization_name,
/// organization: "AS15169 Google LLC"}. Documented unknown
/// sentinels — asn 64512 and organization_name "Unknown" —
/// are dropped instead of being shown as real values. An
/// array-wrapped object (the ?ip= query form) is tolerated
/// even though [geoJsUrl] uses the path form.
ExitIpDetail? parseGeoJs(String body) {
  try {
    Object? decoded = jsonDecode(body);
    if (decoded is List && decoded.isNotEmpty) decoded = decoded.first;
    if (decoded is! Map) return null;
    final String? ip = _s(decoded['ip']);
    if (ip == null) return null;
    final String? countryCode = _s(decoded['country_code']);
    String? isp = _s(decoded['organization_name']);
    if (isp == 'Unknown') isp = null;
    final Object? asnRaw = decoded['asn'];
    String? asn =
        (asnRaw == 64512 || asnRaw == '64512') ? null : _asnLabel(asnRaw);
    if (isp == null || asn == null) {
      final String? org = _s(decoded['organization']);
      final RegExpMatch? m =
          org == null ? null : RegExp(r'^(AS\d+)\s+(.*)$').firstMatch(org);
      if (m != null) {
        asn ??= m.group(1) == 'AS64512' ? null : m.group(1);
        isp ??= m.group(2) == 'Unknown' ? null : m.group(2);
      } else {
        isp ??= org == 'Unknown' ? null : org;
      }
    }
    return ExitIpDetail(
      ip: ip,
      country: _s(decoded['country']) ??
          (countryCode == null
              ? null
              : geoCountryEnglishName(countryCode) ?? countryCode),
      countryCode: normalizeCountryCode(countryCode),
      region: _s(decoded['region']),
      city: _s(decoded['city']),
      isp: isp,
      asn: asn,
      timezone: _s(decoded['timezone']),
      source: 'geojs.io',
    );
  } catch (_) {
    return null;
  }
}

/// ipquery.io lookup URL. Omitting [ip] self-queries the
/// requester (through the mixed inbound that is the pool
/// exit); with [ip] it looks that address up — still sent
/// through the pool, never direct (see library doc).
String ipQueryUrl([String? ip]) =>
    'https://api.ipquery.io/${ip == null ? '' : _ipPath(ip)}?format=json';

/// ipquery.io response: {ip, isp:{asn:"AS15169", org, isp},
/// location:{country, country_code, state, city, timezone}}.
/// Flat field variants are tolerated so a provider-side shape
/// tweak degrades to fewer fields instead of a parse failure.
ExitIpDetail? parseIpQuery(String body) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final String? ip = _s(decoded['ip']);
    if (ip == null) return null;
    final Map<dynamic, dynamic> ispMap =
        decoded['isp'] is Map ? decoded['isp'] as Map : const {};
    final Map<dynamic, dynamic> loc =
        decoded['location'] is Map ? decoded['location'] as Map : const {};
    final String? countryCode =
        _s(loc['country_code']) ?? _s(decoded['country_code']);
    return ExitIpDetail(
      ip: ip,
      country: _s(loc['country']) ??
          _s(decoded['country']) ??
          (countryCode == null
              ? null
              : geoCountryEnglishName(countryCode) ?? countryCode),
      countryCode: normalizeCountryCode(countryCode),
      region: _s(loc['state']) ??
          _s(decoded['state']) ??
          _s(loc['region']) ??
          _s(decoded['region']),
      city: _s(loc['city']) ?? _s(decoded['city']),
      isp: _s(ispMap['isp']) ??
          _s(ispMap['org']) ??
          _s(decoded['isp']) ??
          _s(decoded['org']),
      asn: _asnLabel(ispMap['asn'] ?? decoded['asn']),
      timezone: _s(loc['timezone']) ?? _s(decoded['timezone']),
      source: 'ipquery.io',
    );
  } catch (_) {
    return null;
  }
}

/// country.is lookup URL (extra fields requested explicitly;
/// the bare response is country-only). Omitting [ip]
/// self-queries; with [ip] it still goes through the pool.
String countryIsUrl([String? ip]) =>
    'https://api.country.is/${ip == null ? '' : _ipPath(ip)}'
    '?fields=city,subdivision,asn,location';

/// country.is response: {ip, country:"HK", city,
/// subdivision, asn:{number, organization},
/// location:{time_zone}}. `country` is an ISO code: kept as
/// [ExitIpDetail.countryCode] and mapped to the English name
/// for the raw country text (unknown codes stay as the code
/// rather than guessing). `subdivision` is tolerated as a
/// plain string or a {name/code} object.
ExitIpDetail? parseCountryIs(String body) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final String? ip = _s(decoded['ip']);
    if (ip == null) return null;
    final String? countryRaw = _s(decoded['country']);
    final Object? subdivision = decoded['subdivision'];
    final String? region = subdivision is Map
        ? _s(subdivision['name']) ?? _s(subdivision['code'])
        : _s(subdivision);
    final Map<dynamic, dynamic> asnMap =
        decoded['asn'] is Map ? decoded['asn'] as Map : const {};
    final Map<dynamic, dynamic> loc =
        decoded['location'] is Map ? decoded['location'] as Map : const {};
    return ExitIpDetail(
      ip: ip,
      country: countryRaw == null
          ? null
          : geoCountryEnglishName(countryRaw) ?? countryRaw,
      countryCode:
          normalizeCountryCode(countryRaw) ?? geoCountryCodeForName(countryRaw),
      region: region,
      city: _s(decoded['city']),
      isp: _s(asnMap['organization']) ?? _s(decoded['organization']),
      asn: _asnLabel(asnMap['number'] ?? decoded['asn']),
      timezone: _s(loc['time_zone']) ??
          _s(loc['timezone']) ??
          _s(decoded['timezone']),
      source: 'country.is',
    );
  } catch (_) {
    return null;
  }
}

/// Cloudflare trace endpoint: self-query only (no by-IP form),
/// plain-text `key=value` lines including `ip=` and `loc=HK`.
/// Country-level last resort when every geo provider failed.
const String cloudflareTraceUrl = 'https://www.cloudflare.com/cdn-cgi/trace';

/// Parse a Cloudflare trace body. `loc=XX` (unknown) and
/// `loc=T1` (Tor) carry no country and yield an IP-only
/// detail. The resolver rejects the result when its IP does
/// not match the known exit IP (see library doc).
ExitIpDetail? parseCloudflareTrace(String body) {
  String? ip;
  String? loc;
  for (final String line in body.split('\n')) {
    final int eq = line.indexOf('=');
    if (eq <= 0) continue;
    final String key = line.substring(0, eq).trim();
    final String value = line.substring(eq + 1).trim();
    if (key == 'ip') ip = value;
    if (key == 'loc') loc = value;
  }
  if (ip == null || ip.isEmpty) return null;
  final String? code =
      (loc == null || loc.isEmpty || loc == 'XX' || loc == 'T1') ? null : loc;
  return ExitIpDetail(
    ip: ip,
    country: code == null ? null : geoCountryEnglishName(code) ?? code,
    countryCode: normalizeCountryCode(code),
    source: 'cloudflare.com',
  );
}

/// Geo cache keyed by exit IP, optionally persisted to a JSON
/// [file] (atomic tmp+rename writes, serialised; failures are
/// silent and degrade to memory-only). TTL is quality-graded:
/// complete geo ([ExitIpDetail.isCompleteGeo]) lives [ttl]
/// (7 days); a country-level provisional result lives only
/// [provisionalTtl] (3 hours) so a fuller source is retried
/// soon instead of 未知城市/运营商 sticking for a week. The 429
/// cooldown table lives here too so it persists alongside the
/// entries, bucketed by requester (exit IP / `exit:self` /
/// `baseline:direct`) with per-source durations
/// ([cooldownDurationFor]). Only details that actually carry
/// geo are stored, and a provisional result never overwrites a
/// still-valid complete entry, so a degraded round can never
/// evict a good entry.
class ExitGeoCache {
  ExitGeoCache({
    this.ttl = const Duration(days: 7),
    this.provisionalTtl = const Duration(hours: 3),
    this.capacity = 128,
    this.rateLimitCooldown = const Duration(minutes: 20),
    this.file,
  });

  /// TTL for complete geo.
  final Duration ttl;

  /// TTL for country-level provisional geo. 3 hours: long
  /// enough not to re-burn quota on every card refresh, short
  /// enough that city/ISP get retried the same day.
  final Duration provisionalTtl;
  final int capacity;

  /// Fallback 429 cooldown for sources without a per-source
  /// duration in [cooldownDurationFor].
  final Duration rateLimitCooldown;

  /// Per-source 429 cooldown. Minute-tier sources (geojs.io /
  /// ipquery.io / freeipapi.com / country.is, plus the
  /// ipify / Cloudflare IP probes) recover within minutes, so
  /// 20 minutes avoids re-hitting a hot limit without sidelining
  /// the source for hours. ipwho.is is a daily-quota source:
  /// 18 hours keeps us from re-burning a dead quota the same
  /// day while still recovering before the next day's refresh
  /// cycle is a day old. A server `Retry-After` overrides these
  /// (clamped, see [recordRateLimit]).
  static Duration cooldownDurationFor(String source) =>
      _knownCooldownFor(source) ?? const Duration(minutes: 20);

  static Duration? _knownCooldownFor(String source) => switch (source) {
        'ipwho.is' => const Duration(hours: 18),
        'geojs.io' ||
        'ipquery.io' ||
        'freeipapi.com' ||
        'country.is' ||
        'api.ipify.org' ||
        'cloudflare.com' =>
          const Duration(minutes: 20),
        _ => null,
      };

  /// Cap for a server-provided `Retry-After`: a daily-quota
  /// source may legitimately ask for most of a day (cap 24h);
  /// a minute-tier source asking for longer is not honoured
  /// past 2 hours, or one bad header sidelines it for days.
  static Duration retryAfterCapFor(String source) => source == 'ipwho.is'
      ? const Duration(hours: 24)
      : const Duration(hours: 2);

  /// Optional JSON backing file; null keeps the cache purely
  /// in memory (tests, or when the support directory could not
  /// be resolved).
  final File? file;

  final Map<String, ExitIpDetail> _byIp = <String, ExitIpDetail>{};

  /// `source|ip` (ip = `self` for self-queries) -> cooldown end.
  final Map<String, DateTime> _cooldownUntil = <String, DateTime>{};

  Future<void> _writeChain = Future<void>.value();

  Duration _ttlFor(ExitIpDetail detail) =>
      detail.isCompleteGeo ? ttl : provisionalTtl;

  bool _isExpired(ExitIpDetail detail, DateTime now) {
    final DateTime? at = detail.geoFetchedAt;
    return at == null || now.difference(at) > _ttlFor(detail);
  }

  /// Cached geo for [ip] if still within its quality-graded
  /// TTL at [now], marked as cache-sourced. An expired
  /// complete entry is dropped; an expired provisional entry
  /// is kept (but not returned) so a failed retry round can
  /// still fall back to the known country instead of blanking
  /// to 未知地区 — it just no longer short-circuits the race.
  ExitIpDetail? lookup(String ip, DateTime now) {
    final ExitIpDetail? hit = _byIp[ip];
    if (hit == null) return null;
    if (_isExpired(hit, now)) {
      if (hit.isCompleteGeo) {
        _byIp.remove(ip);
        _schedulePersist();
      }
      return null;
    }
    return hit.copyWith(geoFromCache: true);
  }

  /// Expired provisional geo for [ip], for degraded-round
  /// fallback only (never a race short-circuit).
  ExitIpDetail? _staleProvisional(String ip, DateTime now) {
    final ExitIpDetail? hit = _byIp[ip];
    if (hit == null || hit.isCompleteGeo || !_isExpired(hit, now)) {
      return null;
    }
    return hit.copyWith(geoFromCache: true);
  }

  void store(ExitIpDetail detail, DateTime now) {
    if (!detail.hasGeo) return;
    final ExitIpDetail? existing = _byIp[detail.ip];
    if (existing != null &&
        existing.isCompleteGeo &&
        !detail.isCompleteGeo &&
        !_isExpired(existing, now)) {
      // Downgrade guard: a country-level provisional win must
      // not evict known complete geo for the same IP.
      return;
    }
    _byIp.removeWhere((String _, ExitIpDetail v) => _isExpired(v, now));
    _byIp[detail.ip] = detail.copyWith(
      geoFetchedAt: detail.geoFetchedAt ?? now,
      geoFromCache: false,
      sourceStatuses: const <GeoSourceStatus>[],
    );
    _trimToCapacity();
    _schedulePersist();
  }

  void _trimToCapacity() {
    while (_byIp.length > capacity) {
      // Evict the oldest geo first (insertion order is not
      // fetch order after a disk load).
      String? oldestKey;
      DateTime? oldestAt;
      for (final MapEntry<String, ExitIpDetail> e in _byIp.entries) {
        final DateTime? at = e.value.geoFetchedAt;
        if (oldestAt == null || (at != null && at.isBefore(oldestAt))) {
          oldestKey = e.key;
          oldestAt = at;
        }
      }
      if (oldestKey == null) break;
      _byIp.remove(oldestKey);
    }
  }

  /// Cooldowns are bucketed by requester: the exit IP when
  /// known, `exit:self` for an exit self-query whose IP is not
  /// known yet, and `baseline:direct` for the direct baseline —
  /// so a baseline 429 never cools the exit pool's sources and
  /// vice versa (the old shared `self` bucket did exactly
  /// that). A null bucket keeps the legacy `self` key.
  static String _cooldownKey(String source, String? bucket) =>
      '$source|${bucket ?? 'self'}';

  /// True while [source] is in 429 cooldown for requester
  /// [bucket] at [now]; expired cooldowns are pruned.
  bool isCoolingDown(String source, String? bucket, DateTime now) {
    final String key = _cooldownKey(source, bucket);
    final DateTime? until = _cooldownUntil[key];
    if (until == null) return false;
    if (!now.isBefore(until)) {
      _cooldownUntil.remove(key);
      _schedulePersist();
      return false;
    }
    return true;
  }

  /// Record a 429 from [source] for requester [bucket]: the
  /// source is skipped for [cooldownDurationFor], or for the
  /// server's [retryAfter] when provided — clamped to
  /// [1 minute, retryAfterCapFor] so a `Retry-After: 0` cannot
  /// cause an immediate re-hit and an absurd value cannot
  /// sideline the source for days.
  void recordRateLimit(String source, String? bucket, DateTime now,
      {Duration? retryAfter}) {
    Duration duration = _knownCooldownFor(source) ?? rateLimitCooldown;
    if (retryAfter != null) {
      final Duration cap = retryAfterCapFor(source);
      duration = retryAfter < const Duration(minutes: 1)
          ? const Duration(minutes: 1)
          : (retryAfter > cap ? cap : retryAfter);
    }
    _cooldownUntil[_cooldownKey(source, bucket)] = now.add(duration);
    _schedulePersist();
  }

  void clear() {
    _byIp.clear();
    _cooldownUntil.clear();
    _schedulePersist();
  }

  /// Clear every cached geo entry and cooldown, in memory and
  /// on disk: the backing file (and any tmp sibling) is
  /// deleted, queued behind pending persist writes so a queued
  /// write cannot resurrect cleared data. Completes when the
  /// deletion has run. Backs the UI's 清除地区缓存 entry.
  Future<void> clearAll() {
    _byIp.clear();
    _cooldownUntil.clear();
    final File? f = file;
    if (f == null) return Future<void>.value();
    _writeChain = _writeChain.then((_) async {
      for (final File target in <File>[f, File('${f.path}.tmp')]) {
        try {
          if (await target.exists()) await target.delete();
        } catch (_) {
          // Already gone / IO error: memory is cleared either way.
        }
      }
    });
    return _writeChain;
  }

  int get length => _byIp.length;

  /// Load persisted entries + cooldowns from [file]. Missing,
  /// corrupt or shape-mismatched content is ignored (never
  /// throws); expired entries/cooldowns are dropped and the
  /// rest merge over whatever is already in memory, keeping
  /// the fresher geo per IP.
  Future<void> load([DateTime? now]) async {
    final File? f = file;
    if (f == null) return;
    final DateTime clock = now ?? DateTime.now();
    try {
      if (!await f.exists()) return;
      final Object? decoded = jsonDecode(await f.readAsString());
      if (decoded is! Map) return;
      final Object? entries = decoded['entries'];
      if (entries is List) {
        for (final Object? raw in entries) {
          final ExitIpDetail? detail = _decodeEntry(raw);
          if (detail == null) continue;
          final DateTime at = detail.geoFetchedAt!;
          if (_isExpired(detail, clock)) continue;
          final ExitIpDetail? existing = _byIp[detail.ip];
          if (existing != null &&
              existing.isCompleteGeo &&
              !detail.isCompleteGeo &&
              !_isExpired(existing, clock)) {
            continue;
          }
          if (existing?.geoFetchedAt != null &&
              !existing!.geoFetchedAt!.isBefore(at)) {
            continue;
          }
          _byIp[detail.ip] = detail;
        }
        _trimToCapacity();
      }
      final Object? cooldowns = decoded['cooldowns'];
      if (cooldowns is List) {
        for (final Object? raw in cooldowns) {
          if (raw is! Map) continue;
          final String? source = _s(raw['source']);
          final String? ip = _s(raw['ip']);
          final DateTime? until = DateTime.tryParse(_s(raw['until']) ?? '');
          if (source == null || ip == null || until == null) continue;
          if (!clock.isBefore(until)) continue;
          _cooldownUntil[_cooldownKey(source, ip == 'self' ? null : ip)] =
              until;
        }
      }
    } catch (_) {
      // Corrupt file / IO error: memory-only from here.
    }
  }

  static ExitIpDetail? _decodeEntry(Object? raw) {
    if (raw is! Map) return null;
    final String? ip = _s(raw['ip']);
    final DateTime? at = DateTime.tryParse(_s(raw['geoFetchedAt']) ?? '');
    if (ip == null || at == null) return null;
    final ExitIpDetail detail = ExitIpDetail(
      ip: ip,
      country: _s(raw['country']),
      // Absent in pre-code cache files: display then resolves
      // the country from the English name instead.
      countryCode: normalizeCountryCode(_s(raw['countryCode'])),
      region: _s(raw['region']),
      city: _s(raw['city']),
      isp: _s(raw['isp']),
      asn: _s(raw['asn']),
      timezone: _s(raw['timezone']),
      source: _s(raw['source']) ?? '',
      geoFetchedAt: at,
    );
    return detail.hasGeo ? detail : null;
  }

  Map<String, Object?> _encode() => <String, Object?>{
        'version': 1,
        'entries': <Map<String, Object?>>[
          for (final ExitIpDetail d in _byIp.values)
            <String, Object?>{
              'ip': d.ip,
              'country': d.country,
              'countryCode': d.countryCode,
              'region': d.region,
              'city': d.city,
              'isp': d.isp,
              'asn': d.asn,
              'timezone': d.timezone,
              'source': d.source,
              'geoFetchedAt': d.geoFetchedAt?.toIso8601String(),
            },
        ],
        'cooldowns': <Map<String, Object?>>[
          for (final MapEntry<String, DateTime> e in _cooldownUntil.entries)
            <String, Object?>{
              'source': e.key.split('|').first,
              'ip': e.key.split('|').skip(1).join('|'),
              'until': e.value.toIso8601String(),
            },
        ],
      };

  /// Queue an atomic (tmp + rename) write behind any pending
  /// one; the snapshot is encoded when the write actually runs
  /// so bursts coalesce into the latest state. Failures are
  /// silent: persistence is an optimisation, not a requirement.
  void _schedulePersist() {
    final File? f = file;
    if (f == null) return;
    _writeChain = _writeChain.then((_) async {
      try {
        final File tmp = File('${f.path}.tmp');
        await tmp.writeAsString(jsonEncode(_encode()), flush: true);
        await tmp.rename(f.path);
      } catch (_) {
        // Disk full / vanished directory: stay memory-only.
      }
    });
  }

  /// Completes when every queued persist write has finished
  /// (tests and shutdown; production never waits on it).
  Future<void> flush() => _writeChain;
}

/// Process-wide cache shared by exit and baseline resolution
/// (same IP = same geo, whichever path measured it). Starts
/// memory-only and is swapped for the disk-backed instance by
/// [_ensureExitGeoCacheLoaded] before the first snapshot.
ExitGeoCache _exitGeoCache = ExitGeoCache();
ExitGeoCache get exitGeoCache => _exitGeoCache;

Future<void>? _exitGeoCacheLoad;

/// Lazily attach the on-disk backing file (application support
/// directory) and load it once. Any failure — including the
/// missing-plugin error in widget tests — leaves the
/// memory-only cache in place instead of crashing the card.
Future<void> _ensureExitGeoCacheLoaded() {
  return _exitGeoCacheLoad ??= () async {
    try {
      final Directory dir = await getApplicationSupportDirectory();
      final ExitGeoCache disk = ExitGeoCache(
        file: File('${dir.path}/exit_geo_cache.json'),
      );
      await disk.load();
      // Keep anything measured before the load finished,
      // without letting a provisional memory entry evict a
      // complete disk entry for the same IP.
      for (final MapEntry<String, ExitIpDetail> e
          in _exitGeoCache._byIp.entries) {
        final ExitIpDetail? onDisk = disk._byIp[e.key];
        if (onDisk != null && onDisk.isCompleteGeo && !e.value.isCompleteGeo) {
          continue;
        }
        disk._byIp[e.key] = e.value;
      }
      disk._cooldownUntil.addAll(_exitGeoCache._cooldownUntil);
      _exitGeoCache = disk;
    } catch (_) {
      // Memory-only fallback.
    }
  }();
}

/// Clear the process-wide exit geo cache and every 429
/// cooldown, including the on-disk file, plus the in-memory
/// direct-baseline cache — the data-layer backing for a
/// 清除地区缓存 UI entry. The disk cache is loaded first so a
/// not-yet-loaded file cannot resurrect cleared entries on the
/// next snapshot. The next resolution re-queries from scratch.
Future<void> clearExitGeoCache() async {
  await _ensureExitGeoCacheLoaded();
  _baselineCache.clear();
  await _exitGeoCache.clearAll();
}

/// Parse an HTTP `Retry-After` header value (delta-seconds or
/// HTTP-date) into a duration from [now]; null when absent or
/// unparseable. Negative/past values clamp to zero here; the
/// cooldown recorder applies its own floor and cap.
Duration? parseRetryAfterHeader(String? value, DateTime now) {
  final String v = value?.trim() ?? '';
  if (v.isEmpty) return null;
  final int? seconds = int.tryParse(v);
  if (seconds != null) {
    return seconds <= 0 ? Duration.zero : Duration(seconds: seconds);
  }
  try {
    final DateTime at = HttpDate.parse(v);
    final Duration d = at.difference(now);
    return d.isNegative ? Duration.zero : d;
  } catch (_) {
    return null;
  }
}

/// Raw HTTP outcome for one probe request. [errorKind] is a
/// coarse classification (`timeout` / `network` / `tls`) —
/// exception messages and bodies are deliberately not carried
/// into UI-facing state.
class NetworkHttpResult {
  const NetworkHttpResult(
      {this.statusCode, this.body, this.errorKind, this.retryAfter});

  final int? statusCode;
  final String? body;
  final String? errorKind;

  /// Server-provided `Retry-After` on a 429, when sent.
  final Duration? retryAfter;

  bool get isOk => statusCode == 200 && body != null;
}

/// Injectable GET for the resolvers (tests fake it; production
/// binds it to [_httpGet] with the right proxy credentials, so
/// geo requests still leave via the selected pool).
typedef NetworkHttpGet = Future<NetworkHttpResult> Function(
  String url, {
  Duration timeout,
});

/// [NetworkHttpGet] plus request headers, for lookups whose
/// credential travels in a header instead of the URL
/// (exit-risk B mode's ipapi.is key: `Authorization: Bearer`).
/// Implementations must never log [headers] or the URL.
typedef NetworkHttpGetWithHeaders = Future<NetworkHttpResult> Function(
  String url, {
  Duration timeout,
  Map<String, String>? headers,
});

Future<NetworkHttpResult> _httpGet(
  String url, {
  Duration timeout = const Duration(seconds: 8),
  int proxyPort = 0,
  String username = kLocalProxyUsername,
  String? password,
  Map<String, String>? headers,
}) async {
  final HttpClient client = HttpClient()..connectionTimeout = timeout;
  applyLocalProxy(client,
      port: proxyPort, username: username, password: password);
  try {
    final HttpClientRequest req =
        await client.getUrl(Uri.parse(url)).timeout(timeout);
    req.headers.set(HttpHeaders.userAgentHeader, 'SkyLane');
    headers?.forEach(req.headers.set);
    final HttpClientResponse resp = await req.close().timeout(timeout);
    final String body =
        await resp.transform(utf8.decoder).join().timeout(timeout);
    return NetworkHttpResult(
      statusCode: resp.statusCode,
      body: body,
      retryAfter: resp.statusCode == 429
          ? parseRetryAfterHeader(
              resp.headers.value(HttpHeaders.retryAfterHeader), DateTime.now())
          : null,
    );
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
  const _Attempt(this.status, {this.detail, this.ip, this.retryAfter});

  final GeoSourceStatus status;
  final ExitIpDetail? detail;
  final String? ip;

  /// `Retry-After` from a 429 response, for cooldown recording.
  final Duration? retryAfter;

  bool get geoOk => detail != null && detail!.hasGeo;
}

/// Same address, tolerating representation differences (an
/// expanded vs compressed IPv6 form from a provider must not
/// read as a different exit, nor split the geo cache key).
bool _sameIp(String a, String b) {
  if (a == b) return true;
  final InternetAddress? ia = InternetAddress.tryParse(a);
  final InternetAddress? ib = InternetAddress.tryParse(b);
  if (ia == null || ib == null) return false;
  final List<int> ra = ia.rawAddress;
  final List<int> rb = ib.rawAddress;
  if (ra.length != rb.length) return false;
  for (int i = 0; i < ra.length; i++) {
    if (ra[i] != rb[i]) return false;
  }
  return true;
}

/// One source attempt: never throws, always records why it
/// failed. [parse] returning null on a 200 is a parse failure;
/// a parsed detail without geo fields is 未返回地区 (its IP is
/// still kept as a candidate for the degraded result). When
/// [expectedIp] is set (known exit IP), a detail for a
/// different IP is rejected as `mismatch`.
Future<_Attempt> _attempt(
  NetworkHttpGet get,
  String source,
  String url,
  ExitIpDetail? Function(String body) parse, {
  required Duration timeout,
  String? expectedIp,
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
    return _Attempt(
      GeoSourceStatus(
        source: source,
        ok: false,
        statusCode: r.statusCode,
        errorKind: r.errorKind ?? 'http',
      ),
      retryAfter: r.retryAfter,
    );
  }
  final ExitIpDetail? detail = parse(r.body!);
  if (detail == null) {
    return _Attempt(
        GeoSourceStatus(source: source, ok: false, errorKind: 'parse'));
  }
  if (expectedIp != null && !_sameIp(detail.ip, expectedIp)) {
    // The answer is for a different address than the known
    // exit (a self-query-only source such as the Cloudflare
    // trace egressing via the other family, or a by-IP source
    // falling back to the requester): its region must not be
    // attributed to this exit, and its IP must not become the
    // degraded candidate either.
    return _Attempt(GeoSourceStatus(
      source: source,
      ok: false,
      errorKind: 'mismatch',
      note: '返回 IP 与已知出口不一致',
    ));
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

/// IP-only source attempt (ipify / GeoJS ip.json / Cloudflare
/// trace for the baseline): [parseIp] extracts just the address
/// and any geo in the body is deliberately ignored.
Future<_Attempt> _attemptIpOnly(
  NetworkHttpGet get,
  String source,
  String url,
  String? Function(String body) parseIp, {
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
    return _Attempt(
      GeoSourceStatus(
        source: source,
        ok: false,
        statusCode: r.statusCode,
        errorKind: r.errorKind ?? 'http',
      ),
      retryAfter: r.retryAfter,
    );
  }
  final String? ip = parseIp(r.body!);
  if (ip == null) {
    return _Attempt(
        GeoSourceStatus(source: source, ok: false, errorKind: 'parse'));
  }
  return _Attempt(GeoSourceStatus(source: source, ok: true), ip: ip);
}

Future<_Attempt> _attemptIpify(
  NetworkHttpGet get, {
  required Duration timeout,
}) =>
    _attemptIpOnly(get, 'api.ipify.org', kPublicIpUrl, parseIpifyIp,
        timeout: timeout);

const List<String> _sourceOrder = <String>[
  'api.ipify.org',
  'geojs.io',
  'ipquery.io',
  'freeipapi.com',
  'country.is',
  'ipwho.is',
  'cloudflare.com',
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

/// One geo source in the race: where to ask (by-IP when the
/// exit IP is known, self-query otherwise — always through
/// the injected pool-bound `get`), how to parse, and its own
/// timeout.
class _GeoSourceSpec {
  const _GeoSourceSpec(this.source, this.url, this.parse, this.timeout,
      {this.hedgeable = true});

  final String source;
  final String url;
  final ExitIpDetail? Function(String body) parse;
  final Duration timeout;

  /// Minute-tier sources may join on the hedge timer while an
  /// earlier source is still in flight. Non-hedgeable sources
  /// (daily-quota ipwho.is, country-only Cloudflare trace)
  /// start only once every earlier source has actually failed,
  /// so a merely slow minute-tier source never burns daily
  /// quota or wins a provisional country over a fuller answer
  /// still in flight.
  final bool hedgeable;
}

/// Fixed source order: geojs.io → ipquery.io → freeipapi.com →
/// country.is → ipwho.is → cloudflare.com. country.is sits
/// behind freeipapi because it shares GeoJS's MaxMind data
/// (not an independent redundancy); ipinfo.io was removed
/// (overlaps ipwho.is, shared daily quota, country-code
/// misreports). freeipapi gets a full 5s timeout — the old
/// 3.5s cap cut off its slower free tier.
List<_GeoSourceSpec> _geoSourceSpecs(String? ip, Duration sourceTimeout) {
  final Duration freeTimeout = sourceTimeout > const Duration(seconds: 5)
      ? const Duration(seconds: 5)
      : sourceTimeout;
  return <_GeoSourceSpec>[
    _GeoSourceSpec('geojs.io', geoJsUrl(ip), parseGeoJs, sourceTimeout),
    _GeoSourceSpec('ipquery.io', ipQueryUrl(ip), parseIpQuery, sourceTimeout),
    _GeoSourceSpec(
        'freeipapi.com', freeIpApiUrl(ip), parseFreeIpApi, freeTimeout),
    _GeoSourceSpec(
        'country.is', countryIsUrl(ip), parseCountryIs, sourceTimeout),
    _GeoSourceSpec(
      'ipwho.is',
      ip == null ? 'https://ipwho.is/' : 'https://ipwho.is/${_ipPath(ip)}',
      parseIpWho,
      sourceTimeout,
      hedgeable: false,
    ),
    _GeoSourceSpec('cloudflare.com', cloudflareTraceUrl, parseCloudflareTrace,
        sourceTimeout,
        hedgeable: false),
  ];
}

/// External abandonment handle for a race whose caller settled
/// another way (e.g. a late ipify cache hit): cancelling stops
/// new source starts and discards in-flight results whole.
/// The injectable [NetworkHttpGet] cannot abort an in-flight
/// HTTP request without breaking its signature for every
/// caller, so abandonment is the floor: no new starts, and a
/// loser's late result writes no cache and records no cooldown.
class _RaceCancel {
  bool cancelled = false;
  void Function()? _onCancel;

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    _onCancel?.call();
  }
}

/// Ordered staggered race over [_geoSourceSpecs]: the first
/// source starts immediately; each next minute-tier source
/// joins after [raceDelay] or immediately when an attempt
/// fails (429 / timeout / … auto-switches); non-hedgeable
/// sources (ipwho.is / cloudflare.com) join only when every
/// earlier source has failed. The first geo success wins: the
/// hedge timer is cancelled, no new source starts, and late
/// losers are discarded whole (no status, no cache, no
/// cooldown). Sources in 429 cooldown for this requester
/// [bucket] are skipped with a `cooldown` status instead of
/// being re-hit; sources never started record no status. All
/// sources failing returns a null detail plus every started
/// source's status and any IP a source still revealed.
Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses, String? ip})>
    _raceGeoSources(
  NetworkHttpGet get, {
  String? ip,
  required String bucket,
  required ExitGeoCache cache,
  required DateTime Function() now,
  required Duration raceDelay,
  required Duration sourceTimeout,
  _RaceCancel? cancel,
}) {
  final List<_GeoSourceSpec> specs = _geoSourceSpecs(ip, sourceTimeout);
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
  int nextIndex = 0;
  int started = 0;
  int completed = 0;
  Timer? hedge;
  late final void Function() startNext;

  bool settled() => done.isCompleted || (cancel?.cancelled ?? false);

  void finish(ExitIpDetail? detail) {
    if (done.isCompleted) return;
    hedge?.cancel();
    hedge = null;
    done.complete((
      // Normalise to the probed address form so the cache key
      // and the card agree even when a provider answers with
      // an expanded IPv6 spelling.
      detail: (detail != null && ip != null && detail.ip != ip)
          ? detail.copyWith(ip: ip)
          : detail,
      statuses: _sortedStatuses(statuses),
      ip: detail?.ip ?? candidateIp,
    ));
  }

  cancel?._onCancel = () => finish(null);

  void armHedge() {
    hedge?.cancel();
    hedge = null;
    if (settled() || nextIndex >= specs.length) return;
    // Only minute-tier sources join on the hedge; a daily-quota
    // or trace source waits for actual failures.
    if (!specs[nextIndex].hedgeable) return;
    hedge = Timer(raceDelay, startNext);
  }

  void onAttemptDone(_Attempt r) {
    if (settled()) return; // Late loser: discarded whole.
    completed++;
    statuses.add(r.status);
    candidateIp ??= r.ip ?? r.detail?.ip;
    if (r.geoOk) {
      finish(r.detail);
      return;
    }
    if (nextIndex < specs.length) {
      final _GeoSourceSpec next = specs[nextIndex];
      if (next.hedgeable || completed >= started) {
        // Failure auto-switches minute-tier sources now; a
        // non-hedgeable source starts only once nothing is
        // still in flight (every earlier source failed).
        startNext();
      }
    } else if (completed >= specs.length) {
      finish(null);
    }
  }

  startNext = () {
    if (settled() || nextIndex >= specs.length) return;
    final _GeoSourceSpec spec = specs[nextIndex++];
    started++;
    armHedge();
    if (cache.isCoolingDown(spec.source, bucket, now())) {
      onAttemptDone(_Attempt(GeoSourceStatus(
        source: spec.source,
        ok: false,
        statusCode: 429,
        errorKind: 'cooldown',
      )));
      return;
    }
    _attempt(
      get,
      spec.source,
      spec.url,
      spec.parse,
      timeout: spec.timeout,
      // By-IP answers must be for the queried address;
      // self-query-only sources (trace) must match it too.
      expectedIp: ip,
    ).then((_Attempt r) {
      if (settled()) return; // Loser 429 must not cool the source.
      if (r.status.statusCode == 429) {
        cache.recordRateLimit(spec.source, bucket, now(),
            retryAfter: r.retryAfter);
      }
      onAttemptDone(r);
    });
  };

  startNext();
  return done.future;
}

/// In-flight exit resolutions, for single-flight merging:
/// concurrent calls for the same requester (same cache + same
/// [resolveExitDetail] requesterKey, or the same `get` when no
/// key is given) share one round instead of each burning geo
/// quota. Different pools pass different keys and never merge.
final Map<Object,
        Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>>
    _exitInFlight = <Object,
        Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>>{};

String _cacheHitNote(ExitIpDetail detail) =>
    detail.isCompleteGeo ? '命中 7 天内缓存，未重复查询地区' : '命中 3 小时内国家级暂定缓存，未重复查询地区';

/// Resolve the measured exit detail through [get] (bound to
/// the selected pool in production). See the library doc for
/// the ipify → cache → hedged multi-source geo race → degraded
/// order. A degraded IP-only detail is returned rather than
/// null whenever any source revealed the IP, with cached geo
/// for that IP merged back in; null only when no source
/// answered at all, in which case [onStatuses] still receives
/// every source's failure reason.
///
/// Concurrent calls with the same [requesterKey] (production:
/// the probe username, i.e. the selected pool) are
/// single-flight merged into one round — later callers share
/// the first round's result and timing parameters, and each
/// still receives its own [onStatuses] callback. Without a
/// key, calls sharing the same [get] merge.
Future<ExitIpDetail?> resolveExitDetail({
  required NetworkHttpGet get,
  ExitGeoCache? cache,
  DateTime Function()? now,
  Duration raceDelay = const Duration(milliseconds: 800),
  Duration sourceTimeout = const Duration(seconds: 5),
  String? requesterKey,
  void Function(List<GeoSourceStatus> statuses)? onStatuses,
}) async {
  final ExitGeoCache geoCache = cache ?? exitGeoCache;
  final Object key = (identityHashCode(geoCache), requesterKey ?? get);
  Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>? round =
      _exitInFlight[key];
  if (round == null) {
    round = _resolveExitDetailRound(
      get: get,
      geoCache: geoCache,
      clock: now ?? DateTime.now,
      raceDelay: raceDelay,
      sourceTimeout: sourceTimeout,
    );
    _exitInFlight[key] = round;
    unawaited(round.whenComplete(() {
      if (identical(_exitInFlight[key], round)) _exitInFlight.remove(key);
    }));
  }
  final ({ExitIpDetail? detail, List<GeoSourceStatus> statuses}) result =
      await round;
  onStatuses?.call(result.statuses);
  return result.detail;
}

/// A geo race win, stamped and cached — unless it is only
/// provisional and complete geo for the same IP is already
/// cached, which then wins instead. Shared by the main exit
/// and the IPv6 exit so both get identical TTL / downgrade
/// behaviour. Appends any cache note to [statuses].
ExitIpDetail _finishGeoWin(
  ExitGeoCache geoCache,
  DateTime Function() clock,
  ExitIpDetail detail,
  List<GeoSourceStatus> statuses,
) {
  if (!detail.isCompleteGeo) {
    // A provisional win must not displace known complete geo
    // for the same IP (possible on the self-query path, where
    // the cache could not short-circuit before the race).
    final ExitIpDetail? cached = geoCache.lookup(detail.ip, clock());
    if (cached != null && cached.isCompleteGeo) {
      statuses.add(const GeoSourceStatus(
        source: '本地缓存',
        ok: true,
        note: '本轮仅国家级结果，沿用 7 天内完整缓存地区',
      ));
      return cached;
    }
  }
  final ExitIpDetail stamped = detail.copyWith(
    geoFetchedAt: clock(),
    geoFromCache: false,
  );
  geoCache.store(stamped, clock());
  return stamped;
}

/// Every geo source failed for [knownIp]: degraded IP-only
/// detail, with cached geo for that IP merged back in so known
/// geo never blanks out — including an expired provisional
/// entry, which no longer short-circuits the race but is still
/// better than 未知地区 when the retry round failed too.
/// Shared by the main exit and the IPv6 exit; [source] names
/// how the IP itself was learned.
ExitIpDetail _degradeGeo(
  ExitGeoCache geoCache,
  DateTime Function() clock,
  String knownIp,
  List<GeoSourceStatus> statuses, {
  String source = 'api.ipify.org',
}) {
  final ExitIpDetail degraded = ExitIpDetail(ip: knownIp, source: source);
  final ExitIpDetail? cached = geoCache.lookup(knownIp, clock());
  if (cached != null) {
    statuses.add(GeoSourceStatus(
      source: '本地缓存',
      ok: true,
      note: cached.isCompleteGeo
          ? '本轮查询失败，沿用 7 天内缓存地区'
          : '本轮查询失败，沿用 3 小时内国家级暂定缓存地区',
    ));
    return degraded.mergeGeoFrom(cached);
  }
  final ExitIpDetail? stale = geoCache._staleProvisional(knownIp, clock());
  if (stale != null) {
    statuses.add(const GeoSourceStatus(
      source: '本地缓存',
      ok: true,
      note: '本轮查询失败，沿用已过期的国家级暂定缓存地区',
    ));
    return degraded.mergeGeoFrom(stale);
  }
  return degraded;
}

Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>
    _resolveExitDetailRound({
  required NetworkHttpGet get,
  required ExitGeoCache geoCache,
  required DateTime Function() clock,
  required Duration raceDelay,
  required Duration sourceTimeout,
}) async {
  final List<GeoSourceStatus> statuses = <GeoSourceStatus>[];

  ({ExitIpDetail? detail, List<GeoSourceStatus> statuses}) finish(
      ExitIpDetail? detail) {
    final List<GeoSourceStatus> sorted = _sortedStatuses(statuses);
    return (
      detail: detail?.copyWith(sourceStatuses: sorted),
      statuses: sorted,
    );
  }

  ({ExitIpDetail? detail, List<GeoSourceStatus> statuses}) finishGeo(
          ExitIpDetail detail) =>
      finish(_finishGeoWin(geoCache, clock, detail, statuses));

  ({
    ExitIpDetail? detail,
    List<GeoSourceStatus> statuses
  }) degrade(String? knownIp) => finish(
      knownIp == null ? null : _degradeGeo(geoCache, clock, knownIp, statuses));

  Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>
      geoRaceThenDegrade(String? ip) async {
    final ({
      ExitIpDetail? detail,
      List<GeoSourceStatus> statuses,
      String? ip
    }) race = await _raceGeoSources(
      get,
      ip: ip,
      bucket: ip ?? 'exit:self',
      cache: geoCache,
      now: clock,
      raceDelay: raceDelay,
      sourceTimeout: sourceTimeout,
    );
    statuses.addAll(race.statuses);
    if (race.detail != null) return finishGeo(race.detail!);
    return degrade(race.ip);
  }

  final Future<_Attempt> ipifyFuture =
      _attemptIpify(get, timeout: sourceTimeout);
  // Hedge: if ipify has not answered within raceDelay, start
  // the geo race as a self-query instead of serialising
  // behind a slow ipify; a late ipify cache hit still wins
  // over waiting for geo.
  final Completer<_Attempt?> ipifyHedge = Completer<_Attempt?>();
  final Timer ipifyHedgeTimer = Timer(raceDelay, () {
    if (!ipifyHedge.isCompleted) ipifyHedge.complete(null);
  });
  unawaited(ipifyFuture.then((_Attempt r) {
    ipifyHedgeTimer.cancel();
    if (!ipifyHedge.isCompleted) ipifyHedge.complete(r);
  }));
  final _Attempt? ipifyEarly = await ipifyHedge.future;
  if (ipifyEarly != null) {
    statuses.add(ipifyEarly.status);
    final String? ip = ipifyEarly.ip;
    if (ip != null) {
      final ExitIpDetail? cached = geoCache.lookup(ip, clock());
      if (cached != null) {
        statuses.add(GeoSourceStatus(
          source: '本地缓存',
          ok: true,
          note: _cacheHitNote(cached),
        ));
        return finish(cached);
      }
      return geoRaceThenDegrade(ip);
    }
    return geoRaceThenDegrade(null);
  }

  // Slow ipify: geo race (self-query) runs concurrently.
  final Completer<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>
      done =
      Completer<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>();
  final _RaceCancel raceCancel = _RaceCancel();
  bool ipifyDone = false;
  bool geoDone = false;
  String? knownIp;
  ExitIpDetail? geoDetail;
  String? raceIp;

  void settle() {
    if (done.isCompleted || !ipifyDone || !geoDone) return;
    if (geoDetail != null) {
      done.complete(finishGeo(geoDetail!));
    } else {
      done.complete(degrade(knownIp ?? raceIp));
    }
  }

  Future<void> geoRaceCapture() async {
    final ({
      ExitIpDetail? detail,
      List<GeoSourceStatus> statuses,
      String? ip
    }) race = await _raceGeoSources(
      get,
      bucket: 'exit:self',
      cache: geoCache,
      now: clock,
      raceDelay: raceDelay,
      sourceTimeout: sourceTimeout,
      cancel: raceCancel,
    );
    if (done.isCompleted) return; // Cache hit won; race abandoned.
    statuses.addAll(race.statuses);
    geoDetail = race.detail;
    raceIp = race.ip;
    geoDone = true;
    if (geoDetail != null) {
      // Geo answered first; do not wait on the slow ipify.
      done.complete(finishGeo(geoDetail!));
      return;
    }
    settle();
  }

  unawaited(geoRaceCapture());
  unawaited(ipifyFuture.then((_Attempt r) {
    if (done.isCompleted) return; // Geo won; late ipify discarded.
    ipifyDone = true;
    statuses.add(r.status);
    knownIp = r.ip;
    if (knownIp != null) {
      final ExitIpDetail? cached = geoCache.lookup(knownIp!, clock());
      if (cached != null) {
        statuses.add(GeoSourceStatus(
          source: '本地缓存',
          ok: true,
          note: _cacheHitNote(cached),
        ));
        // Abandon the geo race: no new source starts and
        // in-flight losers are discarded whole.
        raceCancel.cancel();
        done.complete(finish(cached));
        return;
      }
    }
    settle();
  }));
  return done.future;
}

/// IPv6 egress via IPv6-only (AAAA-only) endpoints, hedged:
/// api6.ipify.org first, ipv6.geojs.io joins after 800ms or
/// immediately on failure; first IPv6 answer wins. The old
/// dual-stack api64 probe could never see an IPv6 exit under
/// the default prefer_ipv4 strategy — it dialled over IPv4,
/// got the IPv4 exit back, and the colon check discarded it,
/// so the card showed 未检测到 on nodes with working IPv6.
/// Returns null only when every source failed, which then
/// honestly means no IPv6 egress on this path.
Future<String?> resolveIpv6Exit({
  required NetworkHttpGet get,
  Duration sourceTimeout = const Duration(seconds: 5),
  Duration raceDelay = const Duration(milliseconds: 800),
}) async {
  final Completer<String?> done = Completer<String?>();
  int launched = 0;
  int settled = 0;
  Timer? hedge;
  void finish(String? v6) {
    hedge?.cancel();
    if (!done.isCompleted) done.complete(v6);
  }

  void launch() {
    if (launched >= kPublicIp6Urls.length || done.isCompleted) return;
    final String url = kPublicIp6Urls[launched++];
    unawaited(() async {
      String? v6;
      try {
        final NetworkHttpResult r = await get(url, timeout: sourceTimeout);
        if (r.isOk && r.body != null) {
          final String? ip = parseIpifyIp(r.body!);
          if (ip != null && ip.contains(':')) v6 = ip;
        }
      } catch (_) {
        v6 = null;
      }
      settled++;
      if (v6 != null) {
        finish(v6);
      } else if (settled >= kPublicIp6Urls.length) {
        finish(null);
      } else {
        // Failure auto-switches immediately, no hedge wait.
        launch();
      }
    }());
  }

  launch();
  hedge = Timer(raceDelay, launch);
  return done.future;
}

/// In-flight IPv6 exit resolutions, single-flight merged per
/// requester like the main exit (a double refresh shares one
/// probe + geo round instead of burning quota twice).
final Map<Object,
        Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>>
    _ipv6InFlight = <Object,
        Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>>{};

/// IPv6 exit detail: the IPv6-only probe ([resolveIpv6Exit])
/// learns the address, then its region is really queried —
/// geo cache first (complete 7 days / country-level 3 hours,
/// keyed by the IPv6 address, so a hit re-hits no provider),
/// otherwise the same GeoJS-first hedged multi-source race as
/// the main exit, by-IP endpoints, bucketed by the IPv6
/// address for 429 cooldown. Everything goes through the
/// injected [get] (production: the selected pool's
/// `probe-<poolId>` route), never direct, and the IPv4 exit's
/// region is never borrowed. Null only when no IPv6 exit was
/// measured; a failed geo round returns the IP-only detail
/// with [onStatuses] carrying every source's failure reason
/// so the card can offer an honest retry.
Future<ExitIpDetail?> resolveIpv6ExitDetail({
  required NetworkHttpGet get,
  ExitGeoCache? cache,
  DateTime Function()? now,
  Duration raceDelay = const Duration(milliseconds: 800),
  Duration sourceTimeout = const Duration(seconds: 5),
  String? requesterKey,
  void Function(List<GeoSourceStatus> statuses)? onStatuses,
}) async {
  final ExitGeoCache geoCache = cache ?? exitGeoCache;
  final Object key = (identityHashCode(geoCache), requesterKey ?? get);
  Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>? round =
      _ipv6InFlight[key];
  if (round == null) {
    round = _resolveIpv6ExitDetailRound(
      get: get,
      geoCache: geoCache,
      clock: now ?? DateTime.now,
      raceDelay: raceDelay,
      sourceTimeout: sourceTimeout,
    );
    _ipv6InFlight[key] = round;
    unawaited(round.whenComplete(() {
      if (identical(_ipv6InFlight[key], round)) _ipv6InFlight.remove(key);
    }));
  }
  final ({ExitIpDetail? detail, List<GeoSourceStatus> statuses}) result =
      await round;
  onStatuses?.call(result.statuses);
  return result.detail;
}

Future<({ExitIpDetail? detail, List<GeoSourceStatus> statuses})>
    _resolveIpv6ExitDetailRound({
  required NetworkHttpGet get,
  required ExitGeoCache geoCache,
  required DateTime Function() clock,
  required Duration raceDelay,
  required Duration sourceTimeout,
}) async {
  final String? v6 = await resolveIpv6Exit(
    get: get,
    sourceTimeout: sourceTimeout,
    raceDelay: raceDelay,
  );
  if (v6 == null) {
    return (detail: null, statuses: const <GeoSourceStatus>[]);
  }
  final List<GeoSourceStatus> statuses = <GeoSourceStatus>[];
  final ExitIpDetail? cached = geoCache.lookup(v6, clock());
  if (cached != null) {
    statuses.add(GeoSourceStatus(
      source: '本地缓存',
      ok: true,
      note: _cacheHitNote(cached),
    ));
    final List<GeoSourceStatus> sorted = _sortedStatuses(statuses);
    return (
      detail: cached.copyWith(sourceStatuses: sorted),
      statuses: sorted,
    );
  }
  final ({
    ExitIpDetail? detail,
    List<GeoSourceStatus> statuses,
    String? ip
  }) race = await _raceGeoSources(
    get,
    ip: v6,
    bucket: v6,
    cache: geoCache,
    now: clock,
    raceDelay: raceDelay,
    sourceTimeout: sourceTimeout,
  );
  statuses.addAll(race.statuses);
  final ExitIpDetail detail = race.detail != null
      ? _finishGeoWin(geoCache, clock, race.detail!, statuses)
      : _degradeGeo(geoCache, clock, v6, statuses, source: 'api6.ipify.org');
  final List<GeoSourceStatus> sorted = _sortedStatuses(statuses);
  return (detail: detail.copyWith(sourceStatuses: sorted), statuses: sorted);
}

/// Successful direct baselines, cached in memory only for
/// 5 minutes (never persisted: the real address does not
/// belong in a disk cache), keyed like the single-flight map.
final Map<Object, ({DirectBaseline baseline, DateTime fetchedAt})>
    _baselineCache =
    <Object, ({DirectBaseline baseline, DateTime fetchedAt})>{};

/// In-flight baseline resolutions, single-flight merged per
/// requester like the exit resolution.
final Map<Object, Future<DirectBaseline>> _baselineInFlight =
    <Object, Future<DirectBaseline>>{};

/// How long a successful direct baseline is reused. 5 minutes:
/// the direct egress rarely changes within a card session, and
/// re-asking IP providers on every refresh is exactly the
/// quota self-harm this batch removes. Failures are not
/// cached, so a manual retry always re-measures.
const Duration _baselineCacheTtl = Duration(minutes: 5);

/// Direct baseline in parallel with the proxied probes. Plain
/// requests observe the real direct egress because the app's
/// own package is excluded from the TUN.
///
/// IP-only by design: the leak badge compares IPs (plus DNS
/// resolver / IPv6), and no caller needs a baseline country,
/// so the baseline never runs the geo race — that exposed the
/// real address to six geo providers and cached its geo. The
/// IPv4 chain is serial ipify → GeoJS IP-only → Cloudflare
/// trace (IP extracted, country ignored), so the real address
/// reaches a second provider only when the first actually
/// failed; per-source failure reasons are kept on the result
/// instead of a silent null. 429s cool down in the separate
/// `baseline:direct` bucket. Concurrent calls merge
/// single-flight, and a successful baseline is reused for
/// [_baselineCacheTtl].
Future<DirectBaseline> resolveDirectBaseline({
  required NetworkHttpGet get,
  ExitGeoCache? cache,
  DateTime Function()? now,
  Duration sourceTimeout = const Duration(seconds: 5),
  String? requesterKey,
}) async {
  final ExitGeoCache geoCache = cache ?? exitGeoCache;
  final DateTime Function() clock = now ?? DateTime.now;
  final Object key = (identityHashCode(geoCache), requesterKey ?? get);
  final ({DirectBaseline baseline, DateTime fetchedAt})? cached =
      _baselineCache[key];
  if (cached != null &&
      clock().difference(cached.fetchedAt) <= _baselineCacheTtl) {
    return cached.baseline;
  }
  Future<DirectBaseline>? round = _baselineInFlight[key];
  if (round == null) {
    round = _resolveDirectBaselineRound(
      get: get,
      geoCache: geoCache,
      clock: clock,
      sourceTimeout: sourceTimeout,
    ).then((DirectBaseline baseline) {
      if (baseline.ip != null) {
        _baselineCache[key] = (baseline: baseline, fetchedAt: clock());
      }
      return baseline;
    });
    _baselineInFlight[key] = round;
    unawaited(round.whenComplete(() {
      if (identical(_baselineInFlight[key], round)) {
        _baselineInFlight.remove(key);
      }
    }));
  }
  return round;
}

Future<DirectBaseline> _resolveDirectBaselineRound({
  required NetworkHttpGet get,
  required ExitGeoCache geoCache,
  required DateTime Function() clock,
  required Duration sourceTimeout,
}) async {
  const String bucket = 'baseline:direct';

  Future<_Attempt> attemptIpSource(
    String source,
    String url,
    String? Function(String body) parseIp,
  ) async {
    if (geoCache.isCoolingDown(source, bucket, clock())) {
      return _Attempt(GeoSourceStatus(
        source: source,
        ok: false,
        statusCode: 429,
        errorKind: 'cooldown',
      ));
    }
    final _Attempt r =
        await _attemptIpOnly(get, source, url, parseIp, timeout: sourceTimeout);
    if (r.status.statusCode == 429) {
      geoCache.recordRateLimit(source, bucket, clock(),
          retryAfter: r.retryAfter);
    }
    return r;
  }

  // ipify runs alongside the IPv6 / EDNS probes; the IP-only
  // fallbacks run serially afterwards only if ipify failed.
  final List<Object?> parallel = await Future.wait<Object?>(<Future<Object?>>[
    attemptIpSource('api.ipify.org', kPublicIpUrl, parseIpifyIp),
    resolveIpv6Exit(get: get, sourceTimeout: sourceTimeout),
    get(kEdnsUrl, timeout: sourceTimeout)
        .then((NetworkHttpResult r) => r.isOk ? r.body : null)
        .catchError((Object _) => null),
  ]);
  final _Attempt ipify = parallel[0] as _Attempt;
  final List<GeoSourceStatus> statuses = <GeoSourceStatus>[ipify.status];
  String? ip = ipify.ip;
  if (ip == null) {
    final _Attempt geoJs =
        await attemptIpSource('geojs.io', geoJsIpOnlyUrl, parseIpifyIp);
    statuses.add(geoJs.status);
    ip = geoJs.ip;
  }
  if (ip == null) {
    final _Attempt trace = await attemptIpSource('cloudflare.com',
        cloudflareTraceUrl, (String body) => parseCloudflareTrace(body)?.ip);
    statuses.add(trace.status);
    ip = trace.ip;
  }
  final String? v6 = parallel[1] as String?;
  final String? ednsBody = parallel[2] as String?;
  final ({String ip, String geo})? edns =
      ednsBody == null ? null : parseEdnsDns(ednsBody);
  final List<GeoSourceStatus> sorted = _sortedStatuses(statuses);
  return DirectBaseline(
    ip: ip,
    ipv6: v6,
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
    requesterKey: 'baseline:direct',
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
/// A [NetworkHttpGet] bound to one measurement route: the
/// local mixed inbound authenticated as [username] (a
/// `probe-<poolId>` user measures that pool, exactly as
/// [fetchNetworkSnapshot] does), or direct when [proxyPort]
/// is 0. On-demand detail lookups (exit_detail_risk.dart)
/// route through this so they observe the same selected pool
/// as the exit measurement instead of leaking direct.
NetworkHttpGet proxiedNetworkHttpGet({
  int proxyPort = 0,
  String username = kLocalProxyUsername,
  String? password,
}) {
  return (String url, {Duration timeout = const Duration(seconds: 8)}) =>
      _httpGet(
        url,
        timeout: timeout,
        proxyPort: proxyPort,
        username: username,
        password: password,
      );
}

/// Header-carrying variant of [proxiedNetworkHttpGet] for the
/// exit-risk panel (data/exit_risk.dart): same selected-pool
/// route, plus per-request headers for the ipapi.is key.
NetworkHttpGetWithHeaders proxiedRiskHttpGet({
  int proxyPort = 0,
  String username = kLocalProxyUsername,
  String? password,
}) {
  return (
    String url, {
    Duration timeout = const Duration(seconds: 8),
    Map<String, String>? headers,
  }) =>
      _httpGet(
        url,
        timeout: timeout,
        proxyPort: proxyPort,
        username: username,
        password: password,
        headers: headers,
      );
}

Future<NetworkSnapshot> fetchNetworkSnapshot({
  int proxyPort = 0,
  String username = kLocalProxyUsername,
  String? password,
}) async {
  await _ensureExitGeoCacheLoaded();
  final Stopwatch watch = Stopwatch()..start();
  Future<String?> proxied(String url) =>
      _get(url, proxyPort: proxyPort, username: username, password: password);
  List<GeoSourceStatus> geoStatuses = const <GeoSourceStatus>[];
  List<GeoSourceStatus> ipv6GeoStatuses = const <GeoSourceStatus>[];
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
      // Single-flight per selected pool (probe username), so a
      // double refresh merges but different pools never do.
      requesterKey: 'exit:$username',
      onStatuses: (List<GeoSourceStatus> s) => geoStatuses = s,
    ),
    // IPv6 exit + its own region, through the same selected
    // pool route as the main exit (never direct, never the
    // IPv4 region borrowed).
    resolveIpv6ExitDetail(
      get: (String url, {Duration timeout = const Duration(seconds: 5)}) =>
          _httpGet(
        url,
        timeout: timeout,
        proxyPort: proxyPort,
        username: username,
        password: password,
      ),
      requesterKey: 'exit6:$username',
      onStatuses: (List<GeoSourceStatus> s) => ipv6GeoStatuses = s,
    ),
    proxied(kEdnsUrl),
    _localInterfaces(),
    if (proxyPort > 0) _fetchBaseline(),
  ]);
  watch.stop();
  final ExitIpDetail? exit = results[0] as ExitIpDetail?;
  final ExitIpDetail? v6Detail = results[1] as ExitIpDetail?;
  final String? ednsBody = results[2] as String?;
  final ({String ip, String geo})? edns =
      ednsBody == null ? null : parseEdnsDns(ednsBody);
  return NetworkSnapshot(
    exit: exit,
    ipv6Exit: v6Detail?.ip,
    ipv6ExitDetail: v6Detail,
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
    ipv6GeoSourceStatuses: ipv6GeoStatuses,
  );
}

// ---------------------------------------------------------------------------
// Leak badge assessment
// ---------------------------------------------------------------------------

enum LeakBadgeLevel {
  /// Measured exit differs from the direct baseline and every
  /// judged item was measured. Wording stays 未见…迹象 and names
  /// the scope （所选池 TCP 出口）: one probe cannot prove the
  /// absence of leaks.
  ok,

  /// No suspect trace in what was measured, but some item
  /// (IPv6 egress / node resolver) was not measured, so the
  /// badge must not read as a full pass: 部分未测到.
  partial,

  /// A suspect trace （疑似）: the selected pool's TCP exit (or
  /// its IPv6 egress) equals the direct baseline, or an exit
  /// was measured through a pool expected to block.
  suspect,

  /// Not enough measured data to judge （无法判定）, or the
  /// measurement never went through the selected pool at all
  /// (mixed port closed).
  unknown,

  /// The selected exit is expected to be direct (final-direct
  /// scene, DIRECT member picked): matching the baseline is
  /// the design, not a leak.
  expectedDirect,

  /// The selected exit is expected to block (REJECT member
  /// picked) and no exit was measured: 预计拦截 · 非泄漏， not
  /// a failure and not a leak.
  expectedBlock,
}

class LeakFinding {
  const LeakFinding(
    this.detail, {
    this.suspect = false,
    this.strong = false,
    this.info = false,
  });

  final String detail;

  /// Counts toward a suspect badge.
  final bool suspect;

  /// Strong trace (exact IP equality with the baseline, or an
  /// exit measured despite an expected block).
  final bool strong;

  /// Information only (node resolver, unmeasured items): shown
  /// with an info icon, never as a pass or a suspect trace.
  final bool info;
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

/// Pure leak-badge verdict over one measured snapshot plus its
/// direct baseline, sharing [compareExitVsDirect] with the
/// tools-page leak panel and the full diagnosis so all three
/// agree: exit DIFFERENT from direct is healthy, exit EQUAL to
/// direct is the suspect trace. [expectsDirect]/[expectsBlock]
/// are the caller's knowledge that the selected exit is meant
/// to be direct / blocked; [ipv6Mode] is the settings
/// three-state (`tunnel` / `block` / `direct`) so a by-design
/// direct or blocked IPv6 is not flagged as 裸奔.
/// [measuredViaPool] is false when the mixed port is closed:
/// the snapshot is then a direct measurement, pool selection
/// never happened, and no leak verdict may be drawn from it.
/// [poolSelected] is false when pool selection is unavailable
/// but the mixed port still measured the actual route (LAN
/// sharing): the verdict scope is then 实际路线， not 所选池.
///
/// Honesty constraints baked into the wording: the judged
/// scope is the selected pool's TCP exit (v4 + v6) and the
/// headline says so; exact-IP matches are 疑似 (the probe could
/// in principle be answered by a node sharing the address);
/// the EDNS resolver observed through the selected pool is the
/// pool node's own resolver, NOT the kernel DNS egress, so it
/// is reported as 节点解析器 information and never judged as a
/// DNS leak; and any unmeasured item (IPv6 egress, node
/// resolver) downgrades a clean result to 部分未测到 instead
/// of counting as a pass.
LeakAssessment assessExitLeak({
  required bool connected,
  required bool expectsDirect,
  bool expectsBlock = false,
  bool measuredViaPool = true,
  bool poolSelected = true,
  required NetworkSnapshot snapshot,
  String ipv6Mode = 'tunnel',

  /// UI language for the EDNS geo label inside findings
  /// (the finding copy itself is Chinese until translated);
  /// English UI keeps the provider's geo text verbatim.
  bool chinese = true,
}) {
  if (!connected) {
    return const LeakAssessment(
      level: LeakBadgeLevel.unknown,
      headline: '未连接 · 直连基线',
    );
  }
  if (!measuredViaPool) {
    return const LeakAssessment(
      level: LeakBadgeLevel.unknown,
      headline: '混合端口关闭 · 未作泄漏判定',
      findings: <LeakFinding>[
        LeakFinding(
          '混合端口已关闭，本轮为直连实测，未按所选出口池检测，'
          '不作泄漏判定；开启混合端口后才能选池实测',
          info: true,
        ),
      ],
    );
  }
  final String scope = poolSelected ? '所选池' : '实际路线';
  final ExitIpDetail? exit = snapshot.exit;
  final DirectBaseline? baseline = snapshot.baseline;
  final List<LeakFinding> findings = <LeakFinding>[];
  bool partial = false;

  // Node resolver (EDNS): information only. Via the selected
  // pool it shows the node's resolver, not the kernel DNS
  // egress, so neither equality with the direct resolver nor a
  // region mismatch is a DNS-leak verdict. Not measuring it at
  // all is a missing item and downgrades a clean badge.
  void addNodeResolverFinding() {
    if (snapshot.dnsResolver != null) {
      findings.add(LeakFinding(
        '节点解析器（EDNS 实测）：${snapshot.dnsResolver}'
        '${snapshot.dnsGeo == null ? '' : '（${geoFreeformLabel(snapshot.dnsGeo, chinese: chinese)}）'}；'
        '这是节点侧解析器，不是内核 DNS 出口，未据此判定 DNS 泄漏',
        info: true,
      ));
    } else {
      partial = true;
      findings.add(const LeakFinding(
        '节点解析器未测到（EDNS 无结果）；未据此判定 DNS 泄漏',
        info: true,
      ));
    }
  }

  if (expectsBlock) {
    if (exit == null) {
      return const LeakAssessment(
        level: LeakBadgeLevel.expectedBlock,
        headline: '预计拦截 · 非泄漏',
        findings: <LeakFinding>[
          LeakFinding('当前选择预计拦截，所选池未测到出口，'
              '属预期拦截而非泄漏 / 失败'),
        ],
      );
    }
    findings.add(LeakFinding(
      '预计拦截但仍测到出口 ${exit.ip}，疑似拦截未生效或未走所选出口池',
      suspect: true,
      strong: true,
    ));
    addNodeResolverFinding();
    return LeakAssessment(
      level: LeakBadgeLevel.suspect,
      headline: '疑似泄漏（$scope TCP 出口）',
      findings: findings,
    );
  }

  if (exit == null) {
    return const LeakAssessment(
      level: LeakBadgeLevel.unknown,
      headline: '泄漏判定：出口未测到，无法判定',
    );
  }

  if (expectsDirect) {
    findings.add(const LeakFinding('当前选择预计直连，出口与直连基线一致属预期'));
    addNodeResolverFinding();
    return LeakAssessment(
      level: LeakBadgeLevel.expectedDirect,
      headline: '预计直连 · 非泄漏',
      findings: findings,
    );
  }

  // TCP exit vs direct baseline (shared direction).
  final String? baselineIp =
      exit.ip.contains(':') ? baseline?.ipv6 : baseline?.ip;
  final ExitVsDirect exitVs = compareExitVsDirect(
    exitIp: exit.ip,
    directIp: baselineIp,
  );
  bool exitCompared = false;
  switch (exitVs) {
    case ExitVsDirect.different:
      exitCompared = true;
      findings.add(const LeakFinding('出口与直连基线不同'));
    case ExitVsDirect.same:
      exitCompared = true;
      findings.add(LeakFinding(
        '出口与直连基线一致（${exit.ip}），疑似未走$scope出口',
        suspect: true,
        strong: true,
      ));
    case ExitVsDirect.missingDirect:
      final String? reason = baseline?.error;
      findings.add(LeakFinding(
        reason == null || reason.isEmpty
            ? '直连基线未测到，无法对比出口是否泄漏'
            : '直连基线未测到（$reason），无法对比出口是否泄漏，可点重试刷新',
        info: true,
      ));
    case ExitVsDirect.missingExit:
    case ExitVsDirect.expectedDirect:
    case ExitVsDirect.expectedBlock:
    case ExitVsDirect.exitDespiteBlock:
      // Unreachable: exit is measured and expectation is proxy.
      break;
  }

  addNodeResolverFinding();

  // IPv6 egress, same direction. A missing side is 部分未测到
  // (never a pass); by-design direct/block modes are expected
  // states, not leaks.
  if (ipv6Mode == 'direct') {
    findings.add(const LeakFinding('IPv6 按设置直连，v6 出口为直连属预期'));
  } else if (ipv6Mode == 'block') {
    if (snapshot.ipv6Exit != null &&
        baseline?.ipv6 != null &&
        snapshot.ipv6Exit == baseline!.ipv6) {
      findings.add(LeakFinding(
        'IPv6 出口与直连基线一致（${snapshot.ipv6Exit}），'
        '疑似 IPv6 裸奔绕过出口池',
        suspect: true,
        strong: true,
      ));
    } else if (snapshot.ipv6Exit != null) {
      findings.add(const LeakFinding(
        'IPv6 按设置拦截，所选出口测到 IPv6 出口（与直连基线不同），'
        '不据此判定泄漏',
        info: true,
      ));
    } else if (baseline?.ipv6 != null) {
      findings.add(const LeakFinding(
        'IPv6 按设置拦截，所选出口未测到 IPv6 出口属预期',
      ));
    } else {
      partial = true;
      findings.add(const LeakFinding(
        'IPv6 出口未测到（直连基线亦无 IPv6），部分未测到',
        info: true,
      ));
    }
  } else {
    switch (compareExitVsDirect(
      exitIp: snapshot.ipv6Exit,
      directIp: baseline?.ipv6,
    )) {
      case ExitVsDirect.different:
        findings.add(LeakFinding('IPv6 出口经$scope，未与直连基线一致'));
      case ExitVsDirect.same:
        findings.add(LeakFinding(
          'IPv6 出口与直连基线一致（${snapshot.ipv6Exit}），'
          '疑似 IPv6 裸奔绕过出口池',
          suspect: true,
          strong: true,
        ));
      case ExitVsDirect.missingExit:
        partial = true;
        findings.add(LeakFinding(
          baseline?.ipv6 != null
              ? '直连有 IPv6，所选出口未测到 IPv6 出口'
                  '（节点可能不支持 IPv6），部分未测到'
              : 'IPv6 出口未测到（直连基线亦无 IPv6），部分未测到',
          info: true,
        ));
      case ExitVsDirect.missingDirect:
        partial = true;
        findings.add(const LeakFinding(
          '所选出口测到 IPv6 出口，直连基线未测到 IPv6，'
          '无法对比，部分未测到',
          info: true,
        ));
      case ExitVsDirect.expectedDirect:
      case ExitVsDirect.expectedBlock:
      case ExitVsDirect.exitDespiteBlock:
        break;
    }
  }

  if (findings.any((LeakFinding f) => f.suspect)) {
    return LeakAssessment(
      level: LeakBadgeLevel.suspect,
      headline: '疑似泄漏（$scope TCP 出口）',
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
  if (partial) {
    return LeakAssessment(
      level: LeakBadgeLevel.partial,
      headline: '未见泄漏迹象（$scope TCP 出口）· 部分未测到',
      findings: findings,
    );
  }
  return LeakAssessment(
    level: LeakBadgeLevel.ok,
    headline: '未见泄漏迹象（$scope TCP 出口）',
    findings: findings,
  );
}
