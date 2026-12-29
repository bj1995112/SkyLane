/// Real network egress detail for the home 网络卡片.
///
/// The app's own package is excluded from the TUN (anti-loop), so
/// a plain request ALWAYS observes the direct egress even while
/// connected. While connected the fetches therefore go through
/// the local mixed inbound ([fetchNetworkSnapshot] proxyPort) so
/// kernel routing picks the exit; disconnected they observe the
/// direct baseline. Nothing here is
/// fabricated: a field the provider did not return stays null and
/// the UI renders 未知 / 未检测到 instead of inventing a value.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'net_diagnostics.dart'
    show kEdnsUrl, kPublicIp64Url, parseEdnsDns, parseIpifyIp;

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

class NetworkSnapshot {
  const NetworkSnapshot({
    this.exit,
    this.ipv6Exit,
    this.dnsResolver,
    this.dnsGeo,
    this.interfaces = const <LocalInterfaceInfo>[],
    this.elapsedMs,
    this.fetchedAt,
    this.error,
  });

  final ExitIpDetail? exit;
  final String? ipv6Exit;
  final String? dnsResolver;
  final String? dnsGeo;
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

Future<String?> _get(String url,
    {Duration timeout = const Duration(seconds: 8), int proxyPort = 0}) async {
  final HttpClient client = HttpClient()
    ..connectionTimeout = timeout
    ..findProxy =
        (Uri _) => proxyPort > 0 ? 'PROXY 127.0.0.1:$proxyPort' : 'DIRECT';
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

Future<ExitIpDetail?> _fetchExitDetail({int proxyPort = 0}) async {
  final String? who = await _get('https://ipwho.is/', proxyPort: proxyPort);
  final ExitIpDetail? parsed = who == null ? null : parseIpWho(who);
  if (parsed != null) return parsed;
  final String? info =
      await _get('https://ipinfo.io/json', proxyPort: proxyPort);
  final ExitIpDetail? parsedInfo = info == null ? null : parseIpInfo(info);
  if (parsedInfo != null) return parsedInfo;
  final String? plain =
      await _get('https://api.ipify.org?format=json', proxyPort: proxyPort);
  final String? ip = plain == null ? null : parseIpifyIp(plain);
  return ip == null ? null : ExitIpDetail(ip: ip, source: 'api.ipify.org');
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
/// (required while connected: own package bypasses the TUN).
Future<NetworkSnapshot> fetchNetworkSnapshot({int proxyPort = 0}) async {
  final Stopwatch watch = Stopwatch()..start();
  final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
    _fetchExitDetail(proxyPort: proxyPort),
    _get(kPublicIp64Url, proxyPort: proxyPort),
    _get(kEdnsUrl, proxyPort: proxyPort),
    _localInterfaces(),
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
    interfaces: results[3] as List<LocalInterfaceInfo>,
    elapsedMs: watch.elapsedMilliseconds,
    fetchedAt: DateTime.now(),
    error: exit == null ? '出口 IP 检测失败（网络不可达或超时）' : null,
  );
}
