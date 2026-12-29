/// Real subscription fetching / importing (route A).
///
/// Network access uses dart:io [HttpClient] directly — no extra
/// dependency. Parsing and import-mode mapping reuse lib/core.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/local_proxy_client.dart';
import '../core/models.dart';
import '../core/parsers.dart';

/// One fetched subscription payload plus header-derived metadata.
class FetchedSubscription {
  const FetchedSubscription({
    required this.body,
    this.usedBytes = 0,
    this.totalBytes = 0,
    this.expiresAt,
    this.profileTitle,
    this.finalUrl,
    this.contentType,
    this.fileName,
    this.profileUpdateIntervalHours,
    this.profileWebPageUrl,
    this.requestedFormat = ImportFormatChoice.auto,
    this.effectiveFormat = ImportFormatChoice.auto,
    this.userAgentUsed,
    this.customTemplateId,
    this.usedCustomUserAgent = false,
  });

  final String body;
  final int usedBytes;
  final int totalBytes;
  final DateTime? expiresAt;

  /// `profile-title` header (plain or base64: prefixed), when present.
  final String? profileTitle;

  /// URL after redirects, when it differs / is known.
  final String? finalUrl;

  /// Response `Content-Type` (hint only; panels often lie).
  final String? contentType;

  /// `Content-Disposition` filename, when present.
  final String? fileName;

  /// `profile-update-interval` header, in hours.
  final int? profileUpdateIntervalHours;

  /// `profile-web-page-url` header (provider home page).
  final String? profileWebPageUrl;

  /// Format the user asked for, and the format whose User-Agent
  /// actually produced a usable payload (differs after a fallback
  /// retry). The effective one is remembered per subscription.
  final ImportFormatChoice requestedFormat;
  final ImportFormatChoice effectiveFormat;

  /// User-Agent sent on the successful fetch.
  final String? userAgentUsed;

  /// Custom template used, when [effectiveFormat] is custom.
  final String? customTemplateId;

  /// True when [userAgentUsed] is a user/remembered override rather
  /// than the preset for [effectiveFormat].
  final bool usedCustomUserAgent;

  FetchedSubscription copyWith({
    ImportFormatChoice? requestedFormat,
    ImportFormatChoice? effectiveFormat,
    String? userAgentUsed,
    String? customTemplateId,
    bool clearCustomTemplateId = false,
    bool? usedCustomUserAgent,
  }) =>
      FetchedSubscription(
        body: body,
        usedBytes: usedBytes,
        totalBytes: totalBytes,
        expiresAt: expiresAt,
        profileTitle: profileTitle,
        finalUrl: finalUrl,
        contentType: contentType,
        fileName: fileName,
        profileUpdateIntervalHours: profileUpdateIntervalHours,
        profileWebPageUrl: profileWebPageUrl,
        requestedFormat: requestedFormat ?? this.requestedFormat,
        effectiveFormat: effectiveFormat ?? this.effectiveFormat,
        userAgentUsed: userAgentUsed ?? this.userAgentUsed,
        customTemplateId: clearCustomTemplateId
            ? null
            : (customTemplateId ?? this.customTemplateId),
        usedCustomUserAgent: usedCustomUserAgent ?? this.usedCustomUserAgent,
      );
}

class SubscriptionFetchException implements Exception {
  SubscriptionFetchException(
    this.message, {
    this.statusCode,
    this.retryableWithOtherUserAgent = false,
  });
  final String message;
  final int? statusCode;

  /// True when another client User-Agent might get a usable
  /// payload (panel gating by UA): 401/403/404/406/415 or an empty
  /// body. Network/TLS failures are not retried with other UAs.
  final bool retryableWithOtherUserAgent;
  @override
  String toString() => message;
}

/// Fetches subscription bodies over HTTP(S).
class SubscriptionFetcher {
  SubscriptionFetcher({
    this.timeout = const Duration(seconds: 20),
    this.maxBytes = defaultMaxBytes,
    HttpClient Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? HttpClient.new;

  /// Hard cap on a subscription body. Real payloads (even a
  /// 9k-rule Clash config) are a few MB; anything past this is
  /// a wrong URL / error page / hostile endpoint, and buffering
  /// it unbounded is how the app gets OOM-killed mid-update.
  static const int defaultMaxBytes = 32 * 1024 * 1024;

  /// Overall deadline for connect + response + body, not a
  /// per-stage allowance a slow-drip server can stretch forever.
  final Duration timeout;
  final int maxBytes;
  final HttpClient Function() _clientFactory;

  /// Preset User-Agents per request format. Panels dispatch the
  /// payload shape by UA identifier words, so each preset carries
  /// exactly one family marker: `meta` for Clash YAML, `sing-box`
  /// for sing-box JSON, neither for generic Base64 links. Never
  /// mix markers — panel match order is not controllable.
  static String userAgentFor(ImportFormatChoice format) => switch (format) {
        ImportFormatChoice.singBoxJson =>
          'SFA/1.15.0-beta.6 (sing-box 1.15.0-beta.6; SkyLane/0.1.0)',
        ImportFormatChoice.shareLinks ||
        ImportFormatChoice.base64 =>
          'v2rayNG/1.10.0 SkyLane/0.1.0',
        // auto / clashYaml / custom: Clash YAML is the richest
        // shape (nodes + groups + rules), so ask for it by default.
        _ => 'clash.meta/1.19.0 SkyLane/0.1.0',
      };

  static const String defaultUserAgent = 'clash.meta/1.19.0 SkyLane/0.1.0';

  /// [proxy] is `host:port` of a local HTTP proxy (the mixed
  /// inbound); null fetches directly. [format] selects the preset
  /// User-Agent unless [userAgent] overrides it.
  Future<FetchedSubscription> fetch(
    String url, {
    String? userAgent,
    ImportFormatChoice format = ImportFormatChoice.auto,
    String? proxy,
  }) async {
    final Uri? parsed = Uri.tryParse(url.trim());
    if (parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      throw SubscriptionFetchException('订阅链接无效，请检查链接是否完整');
    }
    // URL-embedded credentials become a Basic Auth header (some
    // panels / self-hosted converters use them); HttpClient does
    // not send userInfo by itself.
    final String userInfo = parsed.userInfo;
    final Uri uri = userInfo.isEmpty ? parsed : parsed.replace(userInfo: '');
    final String effectiveUserAgent =
        (userAgent != null && userAgent.trim().isNotEmpty)
            ? userAgent.trim()
            : userAgentFor(format);
    final HttpClient client = _clientFactory()
      ..connectionTimeout = timeout
      ..userAgent = effectiveUserAgent;
    if (proxy != null && proxy.isNotEmpty) {
      // The local mixed inbound requires auth since it carries
      // reserved probe users; applyLocalProxy resolves the
      // unified internal credential for the running mode
      // (ordinary local user, or the LAN credential when LAN
      // sharing occupies the port), so subscription fetch keeps
      // normal policy routing either way. Only for the loopback
      // endpoint — never send the reserved credentials to some
      // other proxy host.
      final int? proxyPort = proxy.startsWith('127.0.0.1:')
          ? int.tryParse(proxy.substring('127.0.0.1:'.length))
          : null;
      if (proxyPort != null && proxyPort > 0) {
        applyLocalProxy(client, port: proxyPort);
      } else {
        client.findProxy = (Uri _) => 'PROXY $proxy';
      }
    }
    final Stopwatch clock = Stopwatch()..start();
    Duration remaining() {
      final Duration left = timeout - clock.elapsed;
      if (left <= Duration.zero) {
        throw SubscriptionFetchException('订阅拉取超时（${timeout.inSeconds}s）');
      }
      return left;
    }

    try {
      final HttpClientRequest request =
          await client.getUrl(uri).timeout(remaining());
      request.headers.set(HttpHeaders.acceptHeader, '*/*');
      if (userInfo.isNotEmpty) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Basic ${base64Encode(utf8.encode(Uri.decodeComponent(userInfo)))}',
        );
      }
      final HttpClientResponse response =
          await request.close().timeout(remaining());
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>().catchError((_) {});
        throw SubscriptionFetchException(
          '订阅拉取失败：HTTP ${response.statusCode}',
          statusCode: response.statusCode,
          retryableWithOtherUserAgent: const <int>{401, 403, 404, 406, 415}
              .contains(response.statusCode),
        );
      }
      if (response.contentLength > maxBytes) {
        await response.drain<void>().catchError((_) {});
        throw SubscriptionFetchException(
          '订阅内容过大（超过 ${maxBytes ~/ (1024 * 1024)} MB 上限），已拒绝拉取',
        );
      }
      // Stream with the cap enforced as bytes arrive: a lying
      // or absent Content-Length cannot buffer past the limit,
      // and the overall deadline bounds a slow-drip body.
      final List<int> bytes = <int>[];
      final Completer<void> done = Completer<void>();
      late final StreamSubscription<List<int>> sub;
      final Timer deadline = Timer(remaining(), () {
        if (!done.isCompleted) {
          done.completeError(
            SubscriptionFetchException('订阅拉取超时（${timeout.inSeconds}s）'),
          );
        }
        unawaited(sub.cancel());
      });
      sub = response.listen(
        (List<int> chunk) {
          bytes.addAll(chunk);
          if (bytes.length > maxBytes && !done.isCompleted) {
            done.completeError(
              SubscriptionFetchException(
                '订阅内容过大（超过 ${maxBytes ~/ (1024 * 1024)} MB 上限），已拒绝拉取',
              ),
            );
            unawaited(sub.cancel());
          }
        },
        onError: (Object e) {
          if (!done.isCompleted) done.completeError(e);
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      try {
        await done.future;
      } finally {
        deadline.cancel();
      }
      final String body = utf8.decode(bytes, allowMalformed: true);
      if (body.trim().isEmpty) {
        throw SubscriptionFetchException(
          '订阅内容为空',
          retryableWithOtherUserAgent: true,
        );
      }
      final _UserInfo info =
          _parseUserInfo(response.headers.value('subscription-userinfo'));
      final int? updateInterval =
          int.tryParse(response.headers.value('profile-update-interval') ?? '');
      return FetchedSubscription(
        body: body,
        usedBytes: info.usedBytes,
        totalBytes: info.totalBytes,
        expiresAt: info.expiresAt,
        profileTitle:
            _decodeProfileTitle(response.headers.value('profile-title')),
        finalUrl: response.redirects.isEmpty
            ? uri.toString()
            : response.redirects.last.location.toString(),
        contentType: response.headers.contentType?.toString(),
        fileName: _dispositionFileName(
          response.headers.value('content-disposition'),
        ),
        profileUpdateIntervalHours:
            (updateInterval != null && updateInterval > 0)
                ? updateInterval
                : null,
        profileWebPageUrl:
            _nonEmpty(response.headers.value('profile-web-page-url')),
        requestedFormat: format,
        effectiveFormat: format,
        userAgentUsed: effectiveUserAgent,
        usedCustomUserAgent: userAgent != null && userAgent.trim().isNotEmpty,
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

String? _nonEmpty(String? value) {
  final String trimmed = value?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}

/// Extracts `filename=` / RFC 5987 `filename*=UTF-8''...` from a
/// Content-Disposition header.
String? _dispositionFileName(String? header) {
  if (header == null || header.isEmpty) return null;
  final RegExpMatch? star =
      RegExp(r"filename\*\s*=\s*(?:UTF-8'')?([^;]+)", caseSensitive: false)
          .firstMatch(header);
  if (star != null) {
    final String raw = star.group(1)!.trim().replaceAll('"', '');
    try {
      return Uri.decodeComponent(raw);
    } catch (_) {
      return raw;
    }
  }
  final RegExpMatch? plain =
      RegExp(r'filename\s*=\s*"?([^";]+)"?', caseSensitive: false)
          .firstMatch(header);
  return plain?.group(1)?.trim();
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

/// Keeps every imported node — no de-duplication at all, not even
/// for fully identical endpoints. Providers routinely hang several
/// usable nodes off one server:port+credential, and the user asked
/// for the subscription exactly as delivered.
///
/// Kept nodes are only made tellable apart and addressable: same
/// display names get a numeric suffix (`香港 01`, `香港 01 2`, ...)
/// and colliding parser ids (Clash/sing-box ids hash only
/// name@server:port) get a uniquified id so id-keyed stores
/// (latency, pools, compiler tags) never merge two kept nodes.
List<ProxyNode> keepAllImportedNodes(List<ProxyNode> nodes) {
  final Set<String> usedNames = <String>{};
  final Set<String> usedIds = <String>{};
  final List<ProxyNode> kept = <ProxyNode>[];
  for (final ProxyNode n in nodes) {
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
  return kept;
}

/// Canonical endpoint identity (protocol + server + port +
/// credentials + every transport/TLS option), used only to
/// recognise "the same node" across a subscription update so its
/// id (and with it pool membership / latency / favourite) can be
/// carried over across an update (import itself never de-dupes).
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

/// Builds a legacy Tailscale endpoint node. NOT reachable from the
/// UI any more: the bundled libbox build has no Tailscale component,
/// so such nodes are explicitly unsupported (excluded from pools /
/// compiled config with a warning, see ProxyNode.isTailscaleEndpoint).
/// Kept only so stored nodes from older builds round-trip visibly
/// instead of vanishing or compiling as bogus WireGuard.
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
    'custom' => '自定义模板',
    'surge-text' => 'Surge/Quantumult X',
    _ => '未知格式',
  };
}
