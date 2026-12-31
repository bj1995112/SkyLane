/// Standard share-link generation for a node (ss/vmess/vless/trojan/
/// hysteria2/hysteria/tuic/anytls/socks/http), plus a JSON fallback
/// for nodes a standard link cannot carry faithfully (WireGuard,
/// unknown protocols, or options with no link representation such
/// as a TLS certificate PEM, multiple certificate pins or smux).
/// The exported text embeds node credentials.
///
/// The share UI currently calls [shareLinkOf] directly. To switch
/// it to the lossless behaviour it only has to call [shareExportOf]
/// instead: [ShareExport.text] is the link when that is faithful
/// and SkyLane node JSON (re-importable via `parseSubscription`)
/// when it is not, [ShareExport.isJsonFallback] says which, and
/// [ShareExport.lossyFields] names the option keys a plain link
/// would have dropped (for the warning copy).
library;

import 'dart:convert';

import '../core/models.dart';

/// Which form a [ShareExport] took.
enum ShareExportKind { link, json }

/// The recommended share payload for one node.
class ShareExport {
  const ShareExport({
    required this.kind,
    required this.text,
    required this.lossyFields,
  });

  final ShareExportKind kind;

  /// Share link, or SkyLane node JSON when [isJsonFallback].
  final String text;

  /// Connection option keys (plus, rarely, `name`/`method`/
  /// `username`/`uuid`/`protocol`) that a standard share link
  /// would drop or mangle for this node. Empty when the link is
  /// faithful. Local metadata a link never carries (node id,
  /// subscription owner, region, tags, the `manual` provenance
  /// marker) is not listed: it does not
  /// change how the node connects, and the JSON form keeps
  /// region/tags anyway.
  final List<String> lossyFields;

  bool get isJsonFallback => kind == ShareExportKind.json;
}

/// The payload the share UI should offer for [node]: the standard
/// link when it round-trips faithfully, JSON otherwise.
ShareExport shareExportOf(ProxyNode node) {
  final List<String> lossy = shareLinkLossyFields(node);
  if (shareNeedsJsonFallback(node)) {
    return ShareExport(
      kind: ShareExportKind.json,
      text: shareNodeJson(node),
      lossyFields: lossy,
    );
  }
  return ShareExport(
    kind: ShareExportKind.link,
    text: shareLinkOf(node),
    lossyFields: lossy,
  );
}

/// True when no standard link exists for [node] (WireGuard /
/// unknown) or the link would lose connection fields.
bool shareNeedsJsonFallback(ProxyNode node) =>
    node.protocol == ProxyProtocol.wireguard ||
    node.protocol == ProxyProtocol.unknown ||
    shareLinkLossyFields(node).isNotEmpty;

/// Option keys a standard share link cannot carry for [node].
/// Default-deny: an option key with a meaningful value that the
/// protocol's link form has no representation for is listed, so
/// future options fall back to JSON instead of being silently
/// dropped. Values equal to the importer's default (absent
/// `disableSni`, empty strings, empty lists, ...) are not loss.
List<String> shareLinkLossyFields(ProxyNode node) {
  if (node.protocol == ProxyProtocol.wireguard ||
      node.protocol == ProxyProtocol.unknown) {
    final List<String> keys = <String>[
      for (final MapEntry<String, dynamic> e in node.options.entries)
        if (_isMeaningfulOption(node, e.key, e.value)) e.key,
    ]..sort();
    return keys.isEmpty ? const <String>['protocol'] : keys;
  }
  final Set<String> representable = _representableOptionKeys(node);
  final List<String> lossy = <String>[];
  for (final MapEntry<String, dynamic> e in node.options.entries) {
    if (!_isMeaningfulOption(node, e.key, e.value)) continue;
    if (!representable.contains(e.key) ||
        _optionShapeIsLossy(node, e.key, e.value)) {
      lossy.add(e.key);
    }
  }
  // Typed fields the link form cannot express verbatim.
  if (node.name.trim().isEmpty) lossy.add('name');
  if (node.protocol == ProxyProtocol.shadowsocks &&
      (node.method ?? '').contains(':')) {
    lossy.add('method');
  }
  if ((node.protocol == ProxyProtocol.socks ||
          node.protocol == ProxyProtocol.http) &&
      (node.optionString('username') ?? '').contains(':')) {
    lossy.add('username');
  }
  if ((node.protocol == ProxyProtocol.vless ||
          node.protocol == ProxyProtocol.tuic) &&
      ((node.uuid ?? '').contains(':') || (node.uuid ?? '').contains('@'))) {
    lossy.add('uuid');
  }
  // VLESS security/tls contradictions: the link derives one from
  // the other on re-import, so an explicit mismatch would flip.
  if (node.protocol == ProxyProtocol.vless) {
    final String security = (node.optionString('security') ?? '').toLowerCase();
    if (security == 'none' && node.optionBool('tls')) lossy.add('tls');
    if (const <String>{'tls', 'xtls', 'reality'}.contains(security) &&
        node.options['tls'] == false) {
      lossy.add('tls');
    }
  }
  lossy.sort();
  return lossy.toSet().toList();
}

/// Lossless SkyLane node JSON for [node] (the JSON fallback form).
/// Node id and subscription owner are local bookkeeping and are
/// stripped; everything else, options verbatim, is kept so
/// `parseSubscription` re-imports the node unchanged.
String shareNodeJson(ProxyNode node) {
  final Map<String, dynamic> body = node.toJson()
    ..remove('id')
    ..remove('subscriptionId');
  return JsonEncoder.withIndent(
    '  ',
    (Object? value) => value.toString(),
  ).convert(<String, dynamic>{
    'skylaneNodeVersion': 1,
    'node': body,
  });
}

String shareLinkOf(ProxyNode node) {
  final String name = Uri.encodeComponent(node.name);
  final String host =
      node.server.contains(':') ? '[${node.server}]' : node.server;
  final String authority = '$host:${node.port}';
  String opt(String key) => node.optionString(key) ?? '';
  Map<String, String> params(Map<String, String> raw) =>
      raw..removeWhere((String k, String v) => v.isEmpty);
  String query(Map<String, String> raw) {
    final Map<String, String> p = params(raw);
    if (p.isEmpty) return '';
    return '?${p.entries.map((MapEntry<String, String> e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&')}';
  }

  String alpn() {
    final Object? raw = node.options['alpn'];
    if (raw is List) return raw.map((Object? e) => '$e').join(',');
    return raw is String ? raw : '';
  }

  /// The pin a link carries: the single pin, or the first of the
  /// pin list when only the list was stored. Extra distinct pins
  /// in the list are reported by [shareLinkLossyFields].
  String certPin() {
    if (opt('certPinSha256').isNotEmpty) return opt('certPinSha256');
    final Object? list = node.options['certPinSha256List'];
    if (list is List) {
      for (final Object? e in list) {
        if ('$e'.trim().isNotEmpty) return '$e'.trim();
      }
    }
    return '';
  }

  /// Explicit insecure flag. `insecure: false` is meaningful (it
  /// overrides the global skip-verify default in the compiler),
  /// so a stored false is exported as `0`, not dropped.
  String insecureFlag() {
    final Object? raw = node.options['insecure'];
    if (raw == null) return '';
    if (raw is bool) return raw ? '1' : '0';
    final String v = raw.toString().toLowerCase();
    if (const <String>{'true', '1', 'yes'}.contains(v)) return '1';
    if (const <String>{'false', '0', 'no'}.contains(v)) return '0';
    return '';
  }

  String disableSniFlag() => node.optionBool('disableSni') ? '1' : '';

  String headersJson(String key) {
    final Object? raw = node.options[key];
    if (raw is Map && raw.isNotEmpty) {
      return jsonEncode(<String, String>{
        for (final MapEntry<dynamic, dynamic> e in raw.entries)
          e.key.toString(): e.value.toString(),
      });
    }
    return '';
  }

  Map<String, dynamic>? headersMap(String key) {
    final Object? raw = node.options[key];
    if (raw is Map && raw.isNotEmpty) {
      return <String, dynamic>{
        for (final MapEntry<dynamic, dynamic> e in raw.entries)
          e.key.toString(): e.value.toString(),
      };
    }
    return null;
  }

  /// ws/httpupgrade path with the early-data hint re-attached as
  /// `?ed=` (the form Xray links use; the parser strips it back
  /// into `wsMaxEarlyData`).
  String pathWithEarlyData(String path) {
    final int? ed = node.optionInt('wsMaxEarlyData');
    if (ed == null || ed <= 0) return path;
    final int q = path.indexOf('?');
    final String base = q < 0 ? path : path.substring(0, q);
    final List<String> kept = <String>[
      if (q >= 0)
        for (final String pair in path.substring(q + 1).split('&'))
          if (pair.isNotEmpty && pair.split('=').first != 'ed') pair,
    ];
    final String root = base.isEmpty ? '/' : base;
    return '$root?${<String>[...kept, 'ed=$ed'].join('&')}';
  }

  String transportType() =>
      (node.optionString('transportType') ?? '').toLowerCase();

  // Transport query params shared by vless/trojan, per transport:
  // ws/httpupgrade carry wsPath/wsHost, http carries the http*
  // fields, grpc the service name, xhttp its own fields. Stale
  // fields of another transport are not emitted (they are
  // reported lossy instead of silently riding along).
  Map<String, String> transportParams() {
    switch (transportType()) {
      case 'ws':
      case 'websocket':
        return <String, String>{
          'type': 'ws',
          'path': pathWithEarlyData(opt('wsPath')),
          'host': opt('wsHost'),
          'headers': headersJson('wsHeaders'),
        };
      case 'httpupgrade':
        return <String, String>{
          'type': 'httpupgrade',
          'path': pathWithEarlyData(opt('wsPath')),
          'host': opt('wsHost'),
          'headers': headersJson('wsHeaders'),
        };
      case 'grpc':
        return <String, String>{
          'type': 'grpc',
          'serviceName': opt('grpcServiceName'),
        };
      case 'http':
      case 'h2':
        final Object? hosts = node.options['httpHosts'];
        return <String, String>{
          'type': 'http',
          'path': opt('httpPath'),
          'host': hosts is List && hosts.isNotEmpty
              ? hosts.map((Object? e) => '$e').join(',')
              : opt('httpHost'),
          'headers': headersJson('httpHeaders'),
        };
      case 'xhttp':
      case 'splithttp':
        final Object? extra = node.options['xhttpExtra'];
        return <String, String>{
          'type': 'xhttp',
          'path': opt('xhttpPath'),
          'host': opt('xhttpHost'),
          'mode': opt('xhttpMode'),
          // Clash stores extra as a map; the link form is its
          // JSON text.
          'extra': extra == null
              ? ''
              : extra is String
                  ? extra
                  : jsonEncode(extra),
          'headers': headersJson('xhttpHeaders'),
        };
      case 'quic':
        return const <String, String>{'type': 'quic'};
      case '':
        return const <String, String>{};
      default:
        // tcp/raw and preserved unknown transports (kcp, ...).
        return <String, String>{'type': transportType()};
    }
  }

  /// TLS-ish query params every query-form protocol shares; only
  /// the insecure parameter name differs per protocol convention.
  Map<String, String> tlsParams(String insecureKey) => <String, String>{
        'sni': opt('sni'),
        insecureKey: insecureFlag(),
        'alpn': alpn(),
        'fp': opt('fingerprint'),
        'pinSHA256': certPin(),
        'disableSNI': disableSniFlag(),
        'ech': opt('echConfig'),
        'dialer-proxy': opt('dialerProxy'),
      };

  switch (node.protocol) {
    case ProxyProtocol.shadowsocks:
      final String userInfo = base64Url
          .encode(utf8.encode('${node.method ?? ''}:${node.password ?? ''}'))
          .replaceAll('=', '');
      // ShadowTLS rides the SIP002 plugin parameter (the form
      // Clash uses); the parser maps it back to shadowTls*.
      final bool hasShadowTls = opt('plugin').isEmpty &&
          (node.options.containsKey('shadowTlsHost') ||
              node.options.containsKey('shadowTlsPassword') ||
              node.options.containsKey('shadowTlsVersion'));
      final String plugin = hasShadowTls
          ? 'shadow-tls;host=${opt('shadowTlsHost')}'
              ';password=${opt('shadowTlsPassword')}'
              ';version=${node.optionInt('shadowTlsVersion') ?? 3}'
          : opt('plugin').isEmpty
              ? (opt('pluginOpts').isEmpty ? '' : ';${opt('pluginOpts')}')
              : (opt('pluginOpts').isEmpty
                  ? opt('plugin')
                  : '${opt('plugin')};${opt('pluginOpts')}');
      return 'ss://$userInfo@$authority'
          '${query(<String, String>{
            'plugin': plugin,
            'dialer-proxy': opt('dialerProxy'),
          })}#$name';
    case ProxyProtocol.trojan:
      return 'trojan://${Uri.encodeComponent(node.password ?? '')}@$authority'
          '${query(<String, String>{
            ...tlsParams('allowInsecure'),
            'security': opt('security'),
            'pbk': opt('realityPublicKey'),
            'sid': opt('realityShortId'),
            'spx': opt('realitySpiderX'),
            'flow': opt('flow'),
            'packetEncoding': opt('packetEncoding'),
            'encryption': opt('vlessEncryption'),
            ...transportParams(),
          })}#$name';
    case ProxyProtocol.vless:
      // Reality nodes imported from Clash/sing-box carry the
      // public key but no `security` option: derive it, or the
      // exported link silently loses REALITY entirely.
      final String security = opt('security').isNotEmpty
          ? opt('security')
          : (opt('realityPublicKey').isNotEmpty
              ? 'reality'
              : (node.optionBool('tls') ? 'tls' : 'none'));
      return 'vless://${Uri.encodeComponent(node.uuid ?? '')}@$authority'
          '${query(<String, String>{
            'encryption': opt('vlessEncryption').isEmpty
                ? 'none'
                : opt('vlessEncryption'),
            'security': security,
            ...tlsParams('allowInsecure'),
            'pbk': opt('realityPublicKey'),
            'sid': opt('realityShortId'),
            'spx': opt('realitySpiderX'),
            'flow': opt('flow'),
            'packetEncoding': opt('packetEncoding'),
            ...transportParams(),
          })}#$name';
    case ProxyProtocol.vmess:
      final String net = switch (transportType()) {
        '' || 'tcp' || 'raw' || 'none' => 'tcp',
        'websocket' => 'ws',
        'h2' => 'http',
        'splithttp' => 'xhttp',
        final String t => t,
      };
      final Object? hosts = node.options['httpHosts'];
      final (String vmessHost, String vmessPath) = switch (net) {
        'ws' || 'httpupgrade' => (
            opt('wsHost'),
            pathWithEarlyData(opt('wsPath')),
          ),
        'grpc' => ('', opt('grpcServiceName')),
        'http' => (
            hosts is List && hosts.isNotEmpty
                ? hosts.map((Object? e) => '$e').join(',')
                : opt('httpHost'),
            opt('httpPath'),
          ),
        'xhttp' => (opt('xhttpHost'), opt('xhttpPath')),
        _ => ('', ''),
      };
      final Map<String, dynamic>? headers = switch (net) {
        'ws' || 'httpupgrade' => headersMap('wsHeaders'),
        'http' => headersMap('httpHeaders'),
        'xhttp' => headersMap('xhttpHeaders'),
        _ => null,
      };
      final Map<String, dynamic> payload = <String, dynamic>{
        'v': '2',
        'ps': node.name,
        'add': node.server,
        'port': '${node.port}',
        'id': node.uuid ?? '',
        'aid': '${node.optionInt('alterId') ?? 0}',
        'scy': opt('security').isEmpty ? 'auto' : opt('security'),
        'net': net,
        'type': 'none',
        'host': vmessHost,
        'path': vmessPath,
        'tls': node.optionBool('tls') ? 'tls' : '',
        'sni': opt('sni'),
        'fp': opt('fingerprint'),
        'alpn': alpn(),
        if (insecureFlag().isNotEmpty) 'allowInsecure': insecureFlag(),
        if (certPin().isNotEmpty) 'pinSHA256': certPin(),
        if (disableSniFlag().isNotEmpty) 'disableSNI': disableSniFlag(),
        if (opt('echConfig').isNotEmpty) 'ech': opt('echConfig'),
        if (opt('dialerProxy').isNotEmpty) 'dialer-proxy': opt('dialerProxy'),
        if (opt('packetEncoding').isNotEmpty)
          'packetEncoding': opt('packetEncoding'),
        if (node.optionBool('globalPadding')) 'globalPadding': true,
        if (node.optionBool('authenticatedLength')) 'authenticatedLength': true,
        if (headers != null) 'headers': headers,
        if (net == 'xhttp' && opt('xhttpMode').isNotEmpty)
          'mode': opt('xhttpMode'),
        if (net == 'xhttp' && node.options['xhttpExtra'] != null)
          'extra': node.options['xhttpExtra'],
      };
      return 'vmess://${base64.encode(utf8.encode(jsonEncode(payload)))}';
    case ProxyProtocol.hysteria2:
      // Port hopping rides the official `mport` parameter
      // (ranges with `-`, comma-separated); the authority keeps
      // the node's own port.
      final Object? serverPorts = node.options['serverPorts'];
      final String mport = serverPorts is List
          ? serverPorts
              .map((Object? e) => '$e'.trim())
              .where((String e) => e.isNotEmpty)
              .map((String e) {
              final RegExpMatch? range = RegExp(r'^(\d+):(\d+)$').firstMatch(e);
              if (range == null) return e;
              return range.group(1) == range.group(2)
                  ? range.group(1)!
                  : '${range.group(1)}-${range.group(2)}';
            }).join(',')
          : '';
      return 'hysteria2://${Uri.encodeComponent(node.password ?? '')}@$authority'
          '${query(<String, String>{
            ...tlsParams('insecure'),
            'obfs': opt('obfsType'),
            'obfs-password': opt('obfsPassword'),
            'mport': mport,
            'up': '${node.optionInt('upMbps') ?? ''}',
            'down': '${node.optionInt('downMbps') ?? ''}',
          })}#$name';
    case ProxyProtocol.tuic:
      return 'tuic://${Uri.encodeComponent(node.uuid ?? '')}'
          ':${Uri.encodeComponent(node.password ?? '')}@$authority'
          '${query(<String, String>{
            ...tlsParams('allow_insecure'),
            'congestion_control': opt('congestionControl'),
            'udp_relay_mode': opt('udpRelayMode'),
          })}#$name';
    case ProxyProtocol.socks:
    case ProxyProtocol.http:
      final String user = opt('username');
      final String? pass = node.password;
      final String auth = user.isEmpty && (pass == null || pass.isEmpty)
          ? ''
          : pass == null
              ? '${Uri.encodeComponent(user)}@'
              : '${Uri.encodeComponent(user)}:'
                  '${Uri.encodeComponent(pass)}@';
      // https stays https: an http proxy with TLS must not be
      // downgraded to a plaintext http:// link on share.
      final String scheme = node.protocol == ProxyProtocol.socks
          ? switch (opt('version')) {
              '4' => 'socks4',
              '4a' => 'socks4a',
              _ => 'socks5',
            }
          : (node.optionBool('tls') ? 'https' : 'http');
      return '$scheme://$auth$authority'
          '${query(node.protocol == ProxyProtocol.http ? tlsParams('allowInsecure') : <String, String>{
              'dialer-proxy': opt('dialerProxy')
            })}#$name';
    case ProxyProtocol.anytls:
      return 'anytls://${Uri.encodeComponent(node.password ?? '')}@$authority'
          '${query(tlsParams('insecure'))}#$name';
    case ProxyProtocol.hysteria:
      final Map<String, String> tls = tlsParams('insecure')..remove('sni');
      return 'hysteria://$authority'
          '${query(<String, String>{
            'auth': node.password ?? '',
            'peer': opt('sni'),
            ...tls,
            'upmbps': '${node.optionInt('upMbps') ?? ''}',
            'downmbps': '${node.optionInt('downMbps') ?? ''}',
            'obfs': opt('obfsPassword'),
          })}#$name';
    case ProxyProtocol.wireguard:
    case ProxyProtocol.unknown:
      // No widely used single-link format; share the endpoint
      // facts. [shareExportOf] gives JSON for these instead.
      return '${node.name} · ${node.protocol.wireName} · $authority';
  }
}

/// Option keys [shareLinkOf] can express for [node]'s protocol
/// (transport fields only for the node's own transport).
Set<String> _representableOptionKeys(ProxyNode node) {
  final Set<String> tls = <String>{
    'tls',
    'sni',
    'insecure',
    'disableSni',
    'fingerprint',
    'alpn',
    'certPinSha256',
    'certPinSha256List',
    'echConfig',
    'dialerProxy',
    // ECH enabled with a config re-imports as the config alone,
    // which enables ECH identically; without a config it is the
    // DNS-query form a link cannot express.
    if ((node.optionString('echConfig') ?? '').isNotEmpty) 'echEnabled',
  };
  final String transport =
      (node.optionString('transportType') ?? '').toLowerCase();
  final Set<String> transportKeys = switch (transport) {
    'ws' || 'websocket' || 'httpupgrade' => <String>{
        'transportType',
        'wsPath',
        'wsHost',
        'wsHeaders',
        'wsMaxEarlyData',
      },
    'grpc' => <String>{'transportType', 'grpcServiceName'},
    'http' || 'h2' => <String>{
        'transportType',
        'httpPath',
        'httpHost',
        'httpHosts',
        'httpHeaders',
      },
    'xhttp' || 'splithttp' => <String>{
        'transportType',
        'xhttpPath',
        'xhttpHost',
        'xhttpMode',
        'xhttpExtra',
        'xhttpHeaders',
      },
    _ => <String>{'transportType'},
  };
  return switch (node.protocol) {
    ProxyProtocol.shadowsocks => <String>{
        'plugin',
        'pluginOpts',
        'dialerProxy',
        if ((node.optionString('plugin') ?? '').isEmpty) ...<String>{
          'shadowTlsHost',
          'shadowTlsPassword',
          'shadowTlsVersion',
        },
      },
    ProxyProtocol.vmess => <String>{
        ...tls,
        ...transportKeys,
        'security',
        'alterId',
        'packetEncoding',
        'globalPadding',
        'authenticatedLength',
      },
    ProxyProtocol.vless || ProxyProtocol.trojan => <String>{
        ...tls,
        ...transportKeys,
        'security',
        'realityPublicKey',
        'realityShortId',
        'realitySpiderX',
        'flow',
        'packetEncoding',
        'vlessEncryption',
      },
    ProxyProtocol.hysteria2 => <String>{
        ...tls,
        'obfsType',
        'obfsPassword',
        'upMbps',
        'downMbps',
        'serverPorts',
      },
    ProxyProtocol.tuic => <String>{
        ...tls,
        'congestionControl',
        'udpRelayMode',
      },
    ProxyProtocol.anytls => tls,
    ProxyProtocol.hysteria => <String>{
        ...tls,
        'upMbps',
        'downMbps',
        'obfsPassword',
      },
    ProxyProtocol.socks => <String>{'username', 'version', 'dialerProxy'},
    ProxyProtocol.http => <String>{...tls, 'username'},
    ProxyProtocol.wireguard || ProxyProtocol.unknown => const <String>{},
  };
}

/// Whether dropping [key]=[value] would change the node. Empty /
/// default-equal values are not loss; explicit false counts only
/// where false differs from absent (`insecure` overrides the
/// global skip-verify, `multiplexEnabled: false` overrides the
/// global smux switch, `udp: false` is a stored choice).
bool _isMeaningfulOption(ProxyNode node, String key, Object? value) {
  // Local provenance marker on manual/self-built nodes, not a
  // connection field: a shared node is manual on the other side
  // by virtue of being imported, marker or not.
  if (key == 'manual') return false;
  if (value == null) return false;
  if (value is String) return value.trim().isNotEmpty;
  if (value is List) return value.isNotEmpty;
  if (value is Map) return value.isNotEmpty;
  if (value is bool) {
    if (value) return true;
    if (const <String>{'insecure', 'multiplexEnabled', 'udp'}.contains(key)) {
      return true;
    }
    // tls: false is represented for vmess/vless/http (security /
    // scheme); for forced-TLS protocols and ss/socks it is the
    // importer's own default shape.
    return key == 'tls' &&
        const <ProxyProtocol>{
          ProxyProtocol.vmess,
          ProxyProtocol.vless,
          ProxyProtocol.http,
        }.contains(node.protocol);
  }
  if (value is num) {
    if (key == 'wsMaxEarlyData') return value > 0;
    return true;
  }
  return true;
}

/// Representable key whose stored shape the link still mangles.
bool _optionShapeIsLossy(ProxyNode node, String key, Object? value) {
  switch (key) {
    case 'certPinSha256List':
      // Only the first pin rides the link; distinct extra pins
      // would be dropped.
      if (value is! List) return true;
      final Set<String> pins = <String>{
        for (final Object? e in value)
          if ('$e'.trim().isNotEmpty) '$e'.trim(),
      };
      final String single = (node.optionString('certPinSha256') ?? '').trim();
      if (single.isNotEmpty) pins.remove(single);
      return pins.length > 1 || (single.isNotEmpty && pins.isNotEmpty);
    case 'alpn':
      return value is! List && value is! String;
    case 'wsHeaders':
    case 'httpHeaders':
    case 'xhttpHeaders':
      return value is! Map;
    case 'httpHost':
      final Object? hosts = node.options['httpHosts'];
      return hosts is List &&
          hosts.isNotEmpty &&
          '$value'.trim() != '${hosts.first}'.trim();
    case 'serverPorts':
      if (value is! List) return true;
      return value.any((Object? e) {
        final String entry = '$e'.trim();
        return entry.isNotEmpty && !RegExp(r'^\d+([:-]\d+)?$').hasMatch(entry);
      });
    case 'shadowTlsHost':
    case 'shadowTlsPassword':
      // The SIP002 plugin parameter is `;`-separated.
      return '$value'.contains(';');
    case 'version':
      return node.protocol == ProxyProtocol.socks &&
          !const <String>{'4', '4a', '5'}.contains('$value'.trim());
    default:
      return false;
  }
}
