/// Real subscription fetching / importing (route A).
///
/// Network access uses dart:io [HttpClient] directly — no extra
/// dependency. Parsing and import-mode mapping reuse lib/core.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/models.dart';
import '../core/parsers.dart';

/// One fetched subscription payload plus header-derived quota info.
class FetchedSubscription {
  const FetchedSubscription({
    required this.body,
    this.usedBytes = 0,
    this.totalBytes = 0,
    this.expiresAt,
    this.profileTitle,
  });

  final String body;
  final int usedBytes;
  final int totalBytes;
  final DateTime? expiresAt;

  /// `profile-title` header (plain or base64: prefixed), when present.
  final String? profileTitle;
}

class SubscriptionFetchException implements Exception {
  SubscriptionFetchException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Fetches subscription bodies over HTTP(S).
class SubscriptionFetcher {
  SubscriptionFetcher({
    this.timeout = const Duration(seconds: 20),
    HttpClient Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? HttpClient.new;

  final Duration timeout;
  final HttpClient Function() _clientFactory;

  /// Many providers gate the Clash YAML format behind a client UA.
  static const String defaultUserAgent = 'clash.meta/1.18.0 SkyLane/0.1.0';

  /// [proxy] is `host:port` of a local HTTP proxy (the mixed
  /// inbound); null fetches directly.
  Future<FetchedSubscription> fetch(
    String url, {
    String? userAgent,
    String? proxy,
  }) async {
    final Uri? uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw SubscriptionFetchException('订阅链接无效：$url');
    }
    final HttpClient client = _clientFactory()
      ..connectionTimeout = timeout
      ..userAgent = userAgent ?? defaultUserAgent;
    if (proxy != null && proxy.isNotEmpty) {
      client.findProxy = (Uri _) => 'PROXY $proxy';
    }
    try {
      final HttpClientRequest request =
          await client.getUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, '*/*');
      final HttpClientResponse response =
          await request.close().timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>().catchError((_) {});
        throw SubscriptionFetchException(
          '订阅拉取失败：HTTP ${response.statusCode}',
        );
      }
      final List<int> bytes = await response.fold<List<int>>(
          <int>[], (acc, chunk) => acc..addAll(chunk)).timeout(timeout);
      final String body = utf8.decode(bytes, allowMalformed: true);
      if (body.trim().isEmpty) {
        throw SubscriptionFetchException('订阅内容为空');
      }
      final _UserInfo info =
          _parseUserInfo(response.headers.value('subscription-userinfo'));
      return FetchedSubscription(
        body: body,
        usedBytes: info.usedBytes,
        totalBytes: info.totalBytes,
        expiresAt: info.expiresAt,
        profileTitle:
            _decodeProfileTitle(response.headers.value('profile-title')),
      );
    } on SubscriptionFetchException {
      rethrow;
    } on TimeoutException {
      throw SubscriptionFetchException('订阅拉取超时（${timeout.inSeconds}s）');
    } on SocketException catch (e) {
      throw SubscriptionFetchException('网络错误：${e.message}');
    } on HandshakeException {
      throw SubscriptionFetchException('TLS 握手失败，检查链接或系统时间');
    } finally {
      client.close(force: true);
    }
  }
}

class _UserInfo {
  const _UserInfo(this.usedBytes, this.totalBytes, this.expiresAt);
  final int usedBytes;
  final int totalBytes;
  final DateTime? expiresAt;
}

/// Parses `subscription-userinfo: upload=..; download=..; total=..;
/// expire=<unix seconds>`.
_UserInfo _parseUserInfo(String? header) {
  if (header == null || header.isEmpty) return const _UserInfo(0, 0, null);
  int valueOf(String key) {
    final RegExpMatch? m = RegExp('$key\\s*=\\s*(\\d+)').firstMatch(header);
    return m == null ? 0 : int.tryParse(m.group(1)!) ?? 0;
  }

  final int expire = valueOf('expire');
  return _UserInfo(
    valueOf('upload') + valueOf('download'),
    valueOf('total'),
    expire > 0 ? DateTime.fromMillisecondsSinceEpoch(expire * 1000) : null,
  );
}

String? _decodeProfileTitle(String? header) {
  if (header == null || header.trim().isEmpty) return null;
  final String raw = header.trim();
  if (raw.toLowerCase().startsWith('base64:')) {
    return tryDecodeBase64Text(raw.substring(7))?.trim();
  }
  return raw;
}

/// Drops only truly identical nodes — same protocol, server,
/// port, credentials and every transport/TLS option (canonicalised
/// via [nodeConfigIdentityKey], so absent-equivalent spellings like
/// `tls` absent vs `tls: false`, `transportType: tcp`, or a
/// trailing-dot / upper-case server still count as identical).
/// Any difference at all (ws path, SNI, REALITY key, flow, plugin,
/// ...) keeps the node: providers routinely hang several usable
/// nodes off one server:port+credential, and those must never be
/// merged. The first occurrence wins.
///
/// Kept nodes are also made tellable apart and addressable: same
/// display names get a numeric suffix (`香港 01`, `香港 01 2`, ...)
/// and colliding parser ids (Clash/sing-box ids hash only
/// name@server:port) get a uniquified id so id-keyed stores
/// (latency, pools, compiler tags) never merge two kept nodes.
///
/// Returns the kept list and how many exact duplicates were dropped.
(List<ProxyNode>, int) dedupeNodes(List<ProxyNode> nodes) {
  final Set<String> seenIdentities = <String>{};
  final Set<String> usedNames = <String>{};
  final Set<String> usedIds = <String>{};
  final List<ProxyNode> kept = <ProxyNode>[];
  int dropped = 0;
  for (final ProxyNode n in nodes) {
    if (!seenIdentities.add(nodeConfigIdentityKey(n))) {
      dropped++;
      continue;
    }
    String name = n.name;
    if (!usedNames.add(name)) {
      int suffix = 2;
      while (!usedNames.add('$name $suffix')) {
        suffix++;
      }
      name = '$name $suffix';
    }
    String id = n.id;
    if (!usedIds.add(id)) {
      int suffix = 2;
      while (!usedIds.add('$id-$suffix')) {
        suffix++;
      }
      id = '$id-$suffix';
    }
    kept.add(
      (name == n.name && id == n.id)
          ? n
          : ProxyNode(
              id: id,
              name: name,
              protocol: n.protocol,
              server: n.server,
              port: n.port,
              password: n.password,
              uuid: n.uuid,
              method: n.method,
              region: n.region,
              tags: List<String>.of(n.tags),
              subscriptionId: n.subscriptionId,
              options: Map<String, dynamic>.of(n.options),
            ),
    );
  }
  return (kept, dropped);
}

/// Canonical endpoint identity (protocol + server + port +
/// credentials + every transport/TLS option), used only to
/// recognise "the same node" across a subscription update so its
/// id (and with it pool membership / latency / favourite) can be
/// carried over, and by [dedupeNodes] to drop exact repeats only.
String nodeConfigIdentityKey(ProxyNode n) {
  final String server = n.server.trim().toLowerCase();
  return <String>[
    n.protocol.wireName,
    server.endsWith('.') ? server.substring(0, server.length - 1) : server,
    '${n.port}',
    n.uuid ?? '',
    n.password ?? '',
    n.method ?? '',
    _canonicalOptionValue(n.options),
  ].join('|');
}

/// Canonical option encoding: sorted keys; absent-equivalent
/// values (null / false / empty) and the non-identity `manual`
/// marker dropped so `tls` absent and `tls: false` match.
String _canonicalOptionValue(Object? value) {
  if (value is Map) {
    final List<String> keys = value.keys
        .map((Object? k) => '$k')
        .where((String k) => k != 'manual')
        .toList()
      ..sort();
    final List<String> parts = <String>[];
    for (final String k in keys) {
      final Object? v = value[k];
      if (v == null || v == false || v == '') continue;
      if (k == 'transportType' && v == 'tcp') continue;
      if (v is List && v.isEmpty) continue;
      if (v is Map && v.isEmpty) continue;
      parts.add('$k=${_canonicalOptionValue(v)}');
    }
    return '{${parts.join(',')}}';
  }
  if (value is List) {
    return '[${value.map(_canonicalOptionValue).join(',')}]';
  }
  return '$value';
}

/// Groups nodes by region code (`HK`, `JP`, ...; `其他` when unknown),
/// preserving first-seen region order.
Map<String, List<ProxyNode>> groupNodesByRegion(List<ProxyNode> nodes) {
  final Map<String, List<ProxyNode>> groups = <String, List<ProxyNode>>{};
  for (final ProxyNode n in nodes) {
    final String region =
        (n.region == null || n.region!.isEmpty) ? '其他' : n.region!;
    groups.putIfAbsent(region, () => <ProxyNode>[]).add(n);
  }
  return groups;
}

/// Builds a manual socks/http node from the 网页代理 form.
ProxyNode manualProxyNode({
  required String name,
  required ProxyProtocol protocol,
  required String server,
  required int port,
  String? username,
  String? password,
}) {
  final String trimmedName = name.trim().isEmpty ? server : name.trim();
  return ProxyNode(
    id: stableNodeId(
      'manual|${protocol.wireName}|$server|$port|${username ?? ''}',
    ),
    name: trimmedName,
    protocol: protocol,
    server: server.trim(),
    port: port,
    password: (password == null || password.isEmpty) ? null : password,
    region: guessRegion(trimmedName),
    options: <String, dynamic>{
      if (username != null && username.isNotEmpty) 'username': username,
      'manual': true,
    },
  );
}

/// Builds a WireGuard endpoint node from the 端点网络 form.
ProxyNode wireGuardNode({
  required String name,
  required String server,
  required int port,
  required String privateKey,
  required String peerPublicKey,
  String? preSharedKey,
  String localAddress = '172.16.0.2/32',
  int mtu = 1280,
}) {
  final String trimmedName = name.trim().isEmpty ? 'WireGuard' : name.trim();
  return ProxyNode(
    id: stableNodeId('wireguard|$server|$port|$peerPublicKey'),
    name: trimmedName,
    protocol: ProxyProtocol.wireguard,
    server: server.trim(),
    port: port,
    region: guessRegion(trimmedName),
    options: <String, dynamic>{
      'privateKey': privateKey.trim(),
      'peerPublicKey': peerPublicKey.trim(),
      if (preSharedKey != null && preSharedKey.trim().isNotEmpty)
        'preSharedKey': preSharedKey.trim(),
      'localAddress': localAddress.trim(),
      'mtu': mtu,
      'manual': true,
    },
  );
}

/// Builds a Tailscale endpoint node. sing-box models Tailscale as an
/// endpoint with an auth key; stored as a wireguard-protocol node with
/// `endpointType: tailscale` so the compiler route can branch on it.
ProxyNode tailscaleNode({
  required String name,
  required String authKey,
  String? hostname,
  String? controlUrl,
}) {
  final String trimmedName = name.trim().isEmpty ? 'Tailscale' : name.trim();
  return ProxyNode(
    id: stableNodeId('tailscale|${hostname ?? ''}|$trimmedName'),
    name: trimmedName,
    protocol: ProxyProtocol.wireguard,
    server: '',
    port: 0,
    region: guessRegion(trimmedName),
    options: <String, dynamic>{
      'endpointType': 'tailscale',
      'authKey': authKey.trim(),
      if (hostname != null && hostname.trim().isNotEmpty)
        'hostname': hostname.trim(),
      if (controlUrl != null && controlUrl.trim().isNotEmpty)
        'controlUrl': controlUrl.trim(),
      'manual': true,
    },
  );
}

/// Human label for a detected payload format.
String formatLabelOf(String format) {
  return switch (format) {
    'clash-yaml' => 'Clash YAML',
    'singbox-json' => 'sing-box JSON',
    'base64-links' => '分享链接（Base64）',
    'links' => '分享链接',
    _ => '未知格式',
  };
}
