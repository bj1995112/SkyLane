/// Standard share-link generation for a node (ss/vmess/vless/trojan/
/// hysteria2/tuic/socks/http). The link embeds node credentials.
library;

import 'dart:convert';

import '../core/models.dart';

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
    return raw is List ? raw.map((Object? e) => '$e').join(',') : '';
  }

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

  // Transport query params shared by vless/trojan: ws/grpc/
  // httpupgrade carry path+host, xhttp carries its own fields.
  Map<String, String> transportParams() {
    final String type = opt('transportType');
    if (type == 'xhttp') {
      return <String, String>{
        'type': 'xhttp',
        'path': opt('xhttpPath'),
        'host': opt('xhttpHost'),
        'mode': opt('xhttpMode'),
        'extra': opt('xhttpExtra'),
        'headers': headersJson('xhttpHeaders'),
      };
    }
    return <String, String>{
      'type': type,
      'path': opt('wsPath'),
      'host': opt('wsHost'),
      'serviceName': opt('grpcServiceName'),
      'headers': headersJson('wsHeaders'),
    };
  }

  switch (node.protocol) {
    case ProxyProtocol.shadowsocks:
      final String userInfo = base64Url
          .encode(utf8.encode('${node.method ?? ''}:${node.password ?? ''}'))
          .replaceAll('=', '');
      return 'ss://$userInfo@$authority'
          '${query(<String, String>{
            'plugin': opt('plugin').isEmpty
                ? ''
                : (opt('pluginOpts').isEmpty
                    ? opt('plugin')
                    : '${opt('plugin')};${opt('pluginOpts')}'),
          })}#$name';
    case ProxyProtocol.trojan:
      return 'trojan://${Uri.encodeComponent(node.password ?? '')}@$authority'
          '${query(<String, String>{
            'sni': opt('sni'),
            'allowInsecure': node.optionBool('insecure') ? '1' : '',
            'alpn': alpn(),
            'fp': opt('fingerprint'),
            'pinSHA256': opt('certPinSha256'),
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
      return 'vless://${node.uuid ?? ''}@$authority'
          '${query(<String, String>{
            'encryption': 'none',
            'security': security,
            'sni': opt('sni'),
            'fp': opt('fingerprint'),
            'pbk': opt('realityPublicKey'),
            'sid': opt('realityShortId'),
            'spx': opt('realitySpiderX'),
            'flow': opt('flow'),
            'alpn': alpn(),
            'allowInsecure': node.optionBool('insecure') ? '1' : '',
            'pinSHA256': opt('certPinSha256'),
            'packetEncoding': opt('packetEncoding'),
            ...transportParams(),
          })}#$name';
    case ProxyProtocol.vmess:
      final Map<String, dynamic> payload = <String, dynamic>{
        'v': '2',
        'ps': node.name,
        'add': node.server,
        'port': '${node.port}',
        'id': node.uuid ?? '',
        'aid': '${node.optionInt('alterId') ?? 0}',
        'scy': opt('security').isEmpty ? 'auto' : opt('security'),
        'net': opt('transportType').isEmpty ? 'tcp' : opt('transportType'),
        'type': 'none',
        'host': opt('wsHost').isNotEmpty ? opt('wsHost') : opt('httpHost'),
        'path': opt('transportType') == 'grpc'
            ? opt('grpcServiceName')
            : (opt('wsPath').isNotEmpty ? opt('wsPath') : opt('httpPath')),
        'tls': node.optionBool('tls') ? 'tls' : '',
        'sni': opt('sni'),
        'fp': opt('fingerprint'),
        'alpn': alpn(),
      };
      return 'vmess://${base64.encode(utf8.encode(jsonEncode(payload)))}';
    case ProxyProtocol.hysteria2:
      return 'hysteria2://${Uri.encodeComponent(node.password ?? '')}@$authority'
          '${query(<String, String>{
            'sni': opt('sni'),
            'insecure': node.optionBool('insecure') ? '1' : '',
            'obfs': opt('obfsType'),
            'obfs-password': opt('obfsPassword'),
            'alpn': alpn(),
            'pinSHA256': opt('certPinSha256'),
          })}#$name';
    case ProxyProtocol.tuic:
      return 'tuic://${node.uuid ?? ''}:${Uri.encodeComponent(node.password ?? '')}@$authority'
          '${query(<String, String>{
            'sni': opt('sni'),
            'congestion_control': opt('congestionControl'),
            'udp_relay_mode': opt('udpRelayMode'),
            'allow_insecure': node.optionBool('insecure') ? '1' : '',
            'alpn': alpn(),
            'pinSHA256': opt('certPinSha256'),
          })}#$name';
    case ProxyProtocol.socks:
    case ProxyProtocol.http:
      final String user = opt('username');
      final String pass = node.password ?? '';
      final String auth = user.isEmpty
          ? ''
          : '${Uri.encodeComponent(user)}:${Uri.encodeComponent(pass)}@';
      final String scheme =
          node.protocol == ProxyProtocol.socks ? 'socks5' : 'http';
      return '$scheme://$auth$authority#$name';
    case ProxyProtocol.anytls:
      return 'anytls://${Uri.encodeComponent(node.password ?? '')}@$authority'
          '${query(<String, String>{
            'sni': opt('sni'),
            'insecure': node.optionBool('insecure') ? '1' : '',
            'alpn': alpn(),
            'pinSHA256': opt('certPinSha256'),
          })}#$name';
    case ProxyProtocol.hysteria:
      return 'hysteria://$authority'
          '${query(<String, String>{
            'auth': node.password ?? '',
            'peer': opt('sni'),
            'insecure': node.optionBool('insecure') ? '1' : '',
            'upmbps': '${node.optionInt('upMbps') ?? ''}',
            'downmbps': '${node.optionInt('downMbps') ?? ''}',
            'obfs': opt('obfsPassword'),
          })}#$name';
    case ProxyProtocol.wireguard:
    case ProxyProtocol.unknown:
      // No widely used single-link format; share the endpoint facts.
      return '${node.name} · ${node.protocol.wireName} · $authority';
  }
}
