/// On-demand exit-detail extras for the network card's detail
/// sheet: ipquery.io risk flags and the GeoJS PTR hostname.
///
/// Deliberately separate from the geo race in network_info.dart:
/// these lookups run ONLY when the user manually opens the
/// detail sheet (never on card refresh), for the one stack
/// being viewed, through the same selected-pool probe route as
/// the exit measurement (the caller binds [NetworkHttpGet] to
/// the `probe-<poolId>` credential; this file never issues a
/// direct request of its own, so an exit IP is never exposed
/// from the real address). Switching stacks queries the other
/// stack; closing the sheet never retries.
///
/// Sources and honesty rules (checked against the providers;
/// do not add sources here without re-checking):
/// - Risk is ipquery.io only, single source, no racing of risk
///   scores across providers. ipquery has no published terms,
///   so this is best-effort: any failure / rate limit degrades
///   to 未知， never to a guessed value. `risk_score` is
///   ipquery's own score — not a probability, and 0 does not
///   mean residential / clean (datacenter alone adds nothing).
///   A false flag only means ipquery did not detect it
///   （未检出）, never 否 / 干净. The 类型 label is derived from
///   those flags and must not pose as a real proxy protocol
///   type, which no source here can tell.
/// - Hostname comes from GeoJS's official PTR endpoint
///   (`get.geojs.io/v1/dns/ptr/{ip}.json`, `ptr` field); no
///   self-made reverse-DNS lookup. No record / failure = 未知.
/// - No blacklist verdict is produced: there is no compliant
///   free direct source, and public-mirror answers through a
///   pool would be misread. The UI must not show 未上黑名单.
///
/// Caching follows the geo cache's approach, keyed by IP:
/// risk ~1 hour, hostname ~6 hours (including a definitive
/// no-PTR-record answer), single-flight per IP, and a 429
/// cools the source down for that IP (per-source duration /
/// capped `Retry-After`, same table as the geo race) during
/// which the sheet honestly shows the cooldown instead of
/// re-hitting the provider. Other failures are not cached, so
/// reopening the sheet may retry once — but nothing retries
/// on its own.
library;

import 'dart:async';
import 'dart:convert';

import 'network_info.dart';

/// Derived 类型 tags, in display priority order. Derived from
/// ipquery's flags only — not a proxy protocol type.
enum ExitRiskTag { tor, vpn, publicProxy, datacenter, mobile, noneDetected }

/// One ipquery.io risk answer for one exit IP. Every field is
/// nullable: a field the provider did not return stays null
/// and the UI renders 未知 instead of inventing a value. A
/// false flag means 未检出 (not detected), never 否 / 干净.
class ExitRiskDetail {
  const ExitRiskDetail({
    required this.ip,
    this.riskScore,
    this.isDatacenter,
    this.isVpn,
    this.isProxy,
    this.isTor,
    this.isMobile,
    this.fetchedAt,
    this.fromCache = false,
    this.errorKind,
    this.statusCode,
  });

  final String ip;

  /// ipquery's own risk score. Not a probability; 0 does not
  /// mean residential / clean.
  final num? riskScore;
  final bool? isDatacenter;
  final bool? isVpn;
  final bool? isProxy;
  final bool? isTor;
  final bool? isMobile;

  /// When this answer was actually fetched (the original fetch
  /// time when [fromCache]).
  final DateTime? fetchedAt;
  final bool fromCache;

  /// `timeout` / `network` / `tls` / `parse` / `cooldown` /
  /// `mismatch` / `http` when the lookup failed and every
  /// risk field is unknown; null on success.
  final String? errorKind;
  final int? statusCode;

  String get source => 'ipquery.io';
  bool get ok => errorKind == null;

  /// True when at least one risk field actually came back.
  bool get hasData =>
      riskScore != null ||
      isDatacenter != null ||
      isVpn != null ||
      isProxy != null ||
      isTor != null ||
      isMobile != null;

  /// Derived 类型 tags in priority order: every flag ipquery
  /// set, or [ExitRiskTag.noneDetected] when flags came back
  /// and none was set. Empty when nothing is known (lookup
  /// failed, or no flag fields at all) so the UI shows 未知
  /// rather than 未检出 for an unmeasured exit.
  List<ExitRiskTag> get derivedTags {
    if (!ok) return const <ExitRiskTag>[];
    final List<ExitRiskTag> tags = <ExitRiskTag>[
      if (isTor == true) ExitRiskTag.tor,
      if (isVpn == true) ExitRiskTag.vpn,
      if (isProxy == true) ExitRiskTag.publicProxy,
      if (isDatacenter == true) ExitRiskTag.datacenter,
      if (isMobile == true) ExitRiskTag.mobile,
    ];
    if (tags.isNotEmpty) return tags;
    final bool anyFlagKnown = isTor != null ||
        isVpn != null ||
        isProxy != null ||
        isDatacenter != null ||
        isMobile != null;
    return anyFlagKnown
        ? const <ExitRiskTag>[ExitRiskTag.noneDetected]
        : const <ExitRiskTag>[];
  }

  ExitRiskDetail copyWith({bool? fromCache}) => ExitRiskDetail(
        ip: ip,
        riskScore: riskScore,
        isDatacenter: isDatacenter,
        isVpn: isVpn,
        isProxy: isProxy,
        isTor: isTor,
        isMobile: isMobile,
        fetchedAt: fetchedAt,
        fromCache: fromCache ?? this.fromCache,
        errorKind: errorKind,
        statusCode: statusCode,
      );
}

/// One GeoJS PTR hostname answer for one exit IP. [hostname]
/// null means unknown: either no PTR record ([noRecord]) or
/// the lookup failed ([errorKind] set) — the UI shows 未知
/// either way and never invents a name.
class ExitHostnameDetail {
  const ExitHostnameDetail({
    required this.ip,
    this.hostname,
    this.noRecord = false,
    this.fetchedAt,
    this.fromCache = false,
    this.errorKind,
    this.statusCode,
  });

  final String ip;
  final String? hostname;

  /// The provider answered and there is no PTR record.
  final bool noRecord;
  final DateTime? fetchedAt;
  final bool fromCache;

  /// Same coarse kinds as [ExitRiskDetail.errorKind].
  final String? errorKind;
  final int? statusCode;

  String get source => 'geojs.io';
  bool get ok => errorKind == null;

  ExitHostnameDetail copyWith({bool? fromCache}) => ExitHostnameDetail(
        ip: ip,
        hostname: hostname,
        noRecord: noRecord,
        fetchedAt: fetchedAt,
        fromCache: fromCache ?? this.fromCache,
        errorKind: errorKind,
        statusCode: statusCode,
      );
}

/// GeoJS PTR endpoint for [ip]. IPv6 colons are percent-encoded
/// into one path segment, same convention as the by-IP geo
/// endpoints in network_info.dart.
String geoJsPtrUrl(String ip) =>
    'https://get.geojs.io/v1/dns/ptr/${Uri.encodeComponent(ip)}.json';

bool? _flag(Object? v) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  final String t = v?.toString().trim().toLowerCase() ?? '';
  if (t == 'true' || t == '1') return true;
  if (t == 'false' || t == '0') return false;
  return null;
}

num? _score(Object? v) {
  if (v is num) return v;
  return num.tryParse(v?.toString().trim() ?? '');
}

/// Parse an ipquery.io response's risk block:
/// `{ip, risk:{is_mobile, is_vpn, is_tor, is_proxy,
/// is_datacenter, risk_score}}`. Flat top-level variants are
/// tolerated so a provider shape tweak degrades to fewer
/// fields instead of a parse failure. Returns null when the
/// body is not a JSON object, carries no risk fields at all,
/// or answers for a different IP than [expectedIp] (its risk
/// must not be attributed to this exit).
ExitRiskDetail? parseIpQueryRisk(String body, {required String expectedIp}) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final String? ip = decoded['ip']?.toString().trim();
    if (ip != null && ip.isNotEmpty && ip != expectedIp) return null;
    final Map<dynamic, dynamic> risk =
        decoded['risk'] is Map ? decoded['risk'] as Map : const {};
    Object? pick(String key) =>
        risk.containsKey(key) ? risk[key] : decoded[key];
    final ExitRiskDetail detail = ExitRiskDetail(
      ip: expectedIp,
      riskScore: _score(pick('risk_score')),
      isDatacenter: _flag(pick('is_datacenter')),
      isVpn: _flag(pick('is_vpn')),
      isProxy: _flag(pick('is_proxy')),
      isTor: _flag(pick('is_tor')),
      isMobile: _flag(pick('is_mobile')),
    );
    return detail.hasData ? detail : null;
  } catch (_) {
    return null;
  }
}

/// Parse a GeoJS PTR response (`{ptr: "host.example"}`).
/// Returns the hostname, or null when the provider answered
/// with no record (missing / empty `ptr`). Throws
/// [FormatException] when the body is not a JSON object at
/// all, so the resolver can tell 无记录 from 解析失败.
String? parseGeoJsPtr(String body) {
  final Object? decoded = jsonDecode(body);
  if (decoded is! Map) {
    throw const FormatException('PTR response is not a JSON object');
  }
  final Object? raw = decoded['ptr'];
  final String host = raw is List
      ? (raw.isEmpty ? '' : raw.first.toString().trim())
      : (raw?.toString().trim() ?? '');
  // A trailing root dot is presentation, not part of the name.
  final String cleaned =
      host.endsWith('.') ? host.substring(0, host.length - 1) : host;
  return cleaned.isEmpty ? null : cleaned;
}

/// Cooldown store for 429s, bucketed by `source|ip`. The
/// production default shares the geo race's table
/// ([exitGeoCache]) so a risk/PTR 429 also stops the geo race
/// re-hitting that provider for the same IP and vice versa;
/// tests inject an isolated store.
abstract interface class ExitDetailCooldown {
  bool isCoolingDown(String source, String ip, DateTime now);
  void recordRateLimit(String source, String ip, DateTime now,
      {Duration? retryAfter});
}

class _GeoCacheCooldown implements ExitDetailCooldown {
  const _GeoCacheCooldown();

  @override
  bool isCoolingDown(String source, String ip, DateTime now) =>
      exitGeoCache.isCoolingDown(source, ip, now);

  @override
  void recordRateLimit(String source, String ip, DateTime now,
          {Duration? retryAfter}) =>
      exitGeoCache.recordRateLimit(source, ip, now, retryAfter: retryAfter);
}

/// In-memory cooldown store with the geo cache's per-source
/// durations and `Retry-After` clamping (tests, isolation).
class MemoryExitDetailCooldown implements ExitDetailCooldown {
  final Map<String, DateTime> _until = <String, DateTime>{};

  @override
  bool isCoolingDown(String source, String ip, DateTime now) {
    final DateTime? until = _until['$source|$ip'];
    if (until == null) return false;
    if (!now.isBefore(until)) {
      _until.remove('$source|$ip');
      return false;
    }
    return true;
  }

  @override
  void recordRateLimit(String source, String ip, DateTime now,
      {Duration? retryAfter}) {
    Duration duration = ExitGeoCache.cooldownDurationFor(source);
    if (retryAfter != null) {
      final Duration cap = ExitGeoCache.retryAfterCapFor(source);
      duration = retryAfter < const Duration(minutes: 1)
          ? const Duration(minutes: 1)
          : (retryAfter > cap ? cap : retryAfter);
    }
    _until['$source|$ip'] = now.add(duration);
  }
}

/// Risk + hostname resolver with per-IP caching, single-flight
/// merging and 429 cooldown. The HTTP route is supplied per
/// call ([NetworkHttpGet] bound by the caller to the selected
/// pool), so one shared instance keeps its cache across sheet
/// opens and pool switches while every request still leaves
/// via the currently selected pool.
class ExitDetailRiskResolver {
  ExitDetailRiskResolver({
    this.riskTtl = const Duration(hours: 1),
    this.hostnameTtl = const Duration(hours: 6),
    this.timeout = const Duration(seconds: 8),
    DateTime Function()? now,
    ExitDetailCooldown? cooldown,
  })  : _now = now ?? DateTime.now,
        _cooldown = cooldown ?? const _GeoCacheCooldown();

  final Duration riskTtl;
  final Duration hostnameTtl;
  final Duration timeout;
  final DateTime Function() _now;
  final ExitDetailCooldown _cooldown;

  final Map<String, ExitRiskDetail> _riskByIp = <String, ExitRiskDetail>{};
  final Map<String, ExitHostnameDetail> _hostByIp =
      <String, ExitHostnameDetail>{};
  final Map<String, Future<ExitRiskDetail>> _riskInFlight =
      <String, Future<ExitRiskDetail>>{};
  final Map<String, Future<ExitHostnameDetail>> _hostInFlight =
      <String, Future<ExitHostnameDetail>>{};

  void clear() {
    _riskByIp.clear();
    _hostByIp.clear();
  }

  /// ipquery risk for [ip], via [get]. Cache hit (within
  /// [riskTtl]) and 429 cooldown answer without a request;
  /// failures return an unknown detail and are not cached.
  Future<ExitRiskDetail> fetchRisk(String ip, {required NetworkHttpGet get}) {
    final DateTime now = _now();
    final ExitRiskDetail? hit = _riskByIp[ip];
    if (hit != null &&
        hit.fetchedAt != null &&
        now.difference(hit.fetchedAt!) <= riskTtl) {
      return Future<ExitRiskDetail>.value(hit.copyWith(fromCache: true));
    }
    if (_cooldown.isCoolingDown('ipquery.io', ip, now)) {
      return Future<ExitRiskDetail>.value(
          ExitRiskDetail(ip: ip, errorKind: 'cooldown', statusCode: 429));
    }
    return _riskInFlight[ip] ??= _fetchRisk(ip, get).whenComplete(() {
      _riskInFlight.remove(ip);
    });
  }

  Future<ExitRiskDetail> _fetchRisk(String ip, NetworkHttpGet get) async {
    final NetworkHttpResult r = await _request(get, ipQueryUrl(ip));
    if (!r.isOk) return _riskFailure(ip, r);
    final ExitRiskDetail? parsed = parseIpQueryRisk(r.body!, expectedIp: ip);
    if (parsed == null) {
      // Includes an answer for a different IP: unknown, and
      // never attributed to this exit.
      return ExitRiskDetail(ip: ip, errorKind: 'parse');
    }
    final ExitRiskDetail detail = ExitRiskDetail(
      ip: ip,
      riskScore: parsed.riskScore,
      isDatacenter: parsed.isDatacenter,
      isVpn: parsed.isVpn,
      isProxy: parsed.isProxy,
      isTor: parsed.isTor,
      isMobile: parsed.isMobile,
      fetchedAt: _now(),
    );
    _riskByIp[ip] = detail;
    return detail;
  }

  ExitRiskDetail _riskFailure(String ip, NetworkHttpResult r) {
    if (r.statusCode == 429) {
      _cooldown.recordRateLimit('ipquery.io', ip, _now(),
          retryAfter: r.retryAfter);
    }
    return ExitRiskDetail(
      ip: ip,
      errorKind: r.errorKind ?? 'http',
      statusCode: r.statusCode,
    );
  }

  /// GeoJS PTR hostname for [ip], via [get]. A definitive
  /// no-record answer is cached for [hostnameTtl] like a hit;
  /// failures return unknown and are not cached.
  Future<ExitHostnameDetail> fetchHostname(String ip,
      {required NetworkHttpGet get}) {
    final DateTime now = _now();
    final ExitHostnameDetail? hit = _hostByIp[ip];
    if (hit != null &&
        hit.fetchedAt != null &&
        now.difference(hit.fetchedAt!) <= hostnameTtl) {
      return Future<ExitHostnameDetail>.value(hit.copyWith(fromCache: true));
    }
    if (_cooldown.isCoolingDown('geojs.io', ip, now)) {
      return Future<ExitHostnameDetail>.value(
          ExitHostnameDetail(ip: ip, errorKind: 'cooldown', statusCode: 429));
    }
    return _hostInFlight[ip] ??= _fetchHostname(ip, get).whenComplete(() {
      _hostInFlight.remove(ip);
    });
  }

  Future<ExitHostnameDetail> _fetchHostname(
      String ip, NetworkHttpGet get) async {
    final NetworkHttpResult r = await _request(get, geoJsPtrUrl(ip));
    if (!r.isOk) {
      if (r.statusCode == 429) {
        _cooldown.recordRateLimit('geojs.io', ip, _now(),
            retryAfter: r.retryAfter);
      }
      return ExitHostnameDetail(
        ip: ip,
        errorKind: r.errorKind ?? 'http',
        statusCode: r.statusCode,
      );
    }
    final String? hostname;
    try {
      hostname = parseGeoJsPtr(r.body!);
    } catch (_) {
      return ExitHostnameDetail(ip: ip, errorKind: 'parse');
    }
    final ExitHostnameDetail detail = ExitHostnameDetail(
      ip: ip,
      hostname: hostname,
      noRecord: hostname == null,
      fetchedAt: _now(),
    );
    _hostByIp[ip] = detail;
    return detail;
  }

  Future<NetworkHttpResult> _request(NetworkHttpGet get, String url) async {
    try {
      return await get(url, timeout: timeout).timeout(timeout);
    } on TimeoutException {
      return const NetworkHttpResult(errorKind: 'timeout');
    } catch (_) {
      return const NetworkHttpResult(errorKind: 'network');
    }
  }
}

/// Process-wide resolver: its per-IP cache/cooldown survive
/// sheet opens (reopening within the TTL does not re-hit the
/// providers), while each call still routes via the pool the
/// caller binds into `get`.
final ExitDetailRiskResolver exitDetailRiskResolver = ExitDetailRiskResolver();
