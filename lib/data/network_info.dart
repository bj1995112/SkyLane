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
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/local_proxy_client.dart';
import '../core/probe_auth.dart';
import 'net_diagnostics.dart'
    show kEdnsUrl, kPublicIp64Url, kPublicIpUrl, parseEdnsDns, parseIpifyIp;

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
  });

  final String ip;
  final String? country;
  final String? region;
  final String? city;
  final String? isp;
  final String? asn;
  final String? timezone;
  final String source;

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
  const DirectBaseline({this.ip, this.ipv6, this.dnsResolver, this.dnsGeo});

  final String? ip;
  final String? ipv6;
  final String? dnsResolver;
  final String? dnsGeo;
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

Future<String?> _get(
  String url, {
  Duration timeout = const Duration(seconds: 8),
  int proxyPort = 0,
  String username = kLocalProxyUsername,
  String password = kLocalProxyPassword,
}) async {
  final HttpClient client = HttpClient()..connectionTimeout = timeout;
  applyLocalProxy(client,
      port: proxyPort, username: username, password: password);
  try {
    final HttpClientRequest req = await client.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.userAgentHeader, 'SkyLane');
    final HttpClientResponse resp = await req.close().timeout(timeout);
    final String body = await resp.transform(utf8.decoder).join();
    return resp.statusCode == 200 ? body : null;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<ExitIpDetail?> _fetchExitDetail({
  int proxyPort = 0,
  String username = kLocalProxyUsername,
  String password = kLocalProxyPassword,
}) async {
  Future<String?> get(String url) =>
      _get(url, proxyPort: proxyPort, username: username, password: password);
  final String? who = await get('https://ipwho.is/');
  final ExitIpDetail? parsed = who == null ? null : parseIpWho(who);
  if (parsed != null) return parsed;
  final String? info = await get('https://ipinfo.io/json');
  final ExitIpDetail? parsedInfo = info == null ? null : parseIpInfo(info);
  if (parsedInfo != null) return parsedInfo;
  final String? plain = await get(kPublicIpUrl);
  final String? ip = plain == null ? null : parseIpifyIp(plain);
  return ip == null ? null : ExitIpDetail(ip: ip, source: 'api.ipify.org');
}

/// Direct baseline in parallel with the proxied probes. Plain
/// requests observe the real direct egress because the app's
/// own package is excluded from the TUN.
Future<DirectBaseline> _fetchBaseline() async {
  final List<String?> bodies = await Future.wait<String?>(<Future<String?>>[
    _get(kPublicIpUrl),
    _get(kPublicIp64Url),
    _get(kEdnsUrl),
  ]);
  final String? v6 = bodies[1] == null ? null : parseIpifyIp(bodies[1]!);
  final ({String ip, String geo})? edns =
      bodies[2] == null ? null : parseEdnsDns(bodies[2]!);
  return DirectBaseline(
    ip: bodies[0] == null ? null : parseIpifyIp(bodies[0]!),
    ipv6: (v6 != null && v6.contains(':')) ? v6 : null,
    dnsResolver: edns?.ip,
    dnsGeo: (edns != null && edns.geo.isNotEmpty) ? edns.geo : null,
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
/// badge. [password] only differs from the reserved constant in
/// the LAN-shares-mixed-port configuration, where the caller
/// passes the LAN credentials and per-pool probing is off.
Future<NetworkSnapshot> fetchNetworkSnapshot({
  int proxyPort = 0,
  String username = kLocalProxyUsername,
  String password = kLocalProxyPassword,
}) async {
  final Stopwatch watch = Stopwatch()..start();
  Future<String?> proxied(String url) =>
      _get(url, proxyPort: proxyPort, username: username, password: password);
  final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
    _fetchExitDetail(
        proxyPort: proxyPort, username: username, password: password),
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
    error: exit == null ? '出口 IP 检测失败（网络不可达或超时）' : null,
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
      findings.add(const LeakFinding('直连基线未测到，无法对比出口是否泄漏'));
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
