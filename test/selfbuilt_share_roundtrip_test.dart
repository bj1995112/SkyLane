/// Share-export round trips for self-built / manual nodes:
/// import -> export -> re-import must not lose connection fields
/// for the nine link protocols (ss/vmess/vless/trojan/hysteria2/
/// tuic/anytls/socks/http, plus legacy hysteria), and nodes a
/// standard link cannot carry must fall back to SkyLane node JSON
/// that `parseSubscription` re-imports losslessly.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/share_link.dart';

const String _uuid = '11111111-2222-3333-4444-555555555555';

/// Typed fields plus every option of [a] must survive in [b].
void _expectSameNode(ProxyNode a, ProxyNode b) {
  expect(b.name, a.name, reason: 'name');
  expect(b.protocol, a.protocol, reason: 'protocol');
  expect(b.server, a.server, reason: 'server');
  expect(b.port, a.port, reason: 'port');
  expect(b.password, a.password, reason: 'password');
  expect(b.uuid, a.uuid, reason: 'uuid');
  expect(b.method, a.method, reason: 'method');
  for (final MapEntry<String, dynamic> e in a.options.entries) {
    expect(b.options[e.key], e.value, reason: 'option ${e.key}');
  }
}

/// Export [node] as a link and re-import it; the link must be
/// judged lossless and every field must survive.
ProxyNode _linkRoundTrip(ProxyNode node) {
  expect(shareLinkLossyFields(node), isEmpty,
      reason: '${node.protocol} link should be lossless');
  expect(shareNeedsJsonFallback(node), isFalse);
  final ShareExport export = shareExportOf(node);
  expect(export.kind, ShareExportKind.link);
  expect(export.text, shareLinkOf(node));
  final ProxyNode back = parseShareLink(export.text);
  _expectSameNode(node, back);
  return back;
}

ProxyNode _node(
  ProxyProtocol protocol,
  Map<String, dynamic> options, {
  String name = 'Node',
  String server = 'node.example.com',
  int port = 443,
  String? password = 'pw',
  String? uuid,
  String? method,
}) =>
    ProxyNode(
      id: 'test-${protocol.wireName}',
      name: name,
      protocol: protocol,
      server: server,
      port: port,
      password: password,
      uuid: uuid,
      method: method,
      options: options,
    );

void main() {
  group('import -> export -> re-import (nine protocols)', () {
    final String ssUserInfo =
        base64Url.encode(utf8.encode('aes-256-gcm:ss-pw')).replaceAll('=', '');
    final String vmessLink = 'vmess://${base64.encode(utf8.encode(jsonEncode(
      <String, dynamic>{
        'v': '2',
        'ps': 'VMess Node',
        'add': 'vmess.example.com',
        'port': '8443',
        'id': _uuid,
        'aid': '0',
        'scy': 'aes-128-gcm',
        'net': 'ws',
        'type': 'none',
        'host': 'cdn.example.com',
        'path': '/ws?ed=2048',
        'tls': 'tls',
        'sni': 'sni.example.com',
        'fp': 'chrome',
        'alpn': 'h2,http/1.1',
        'allowInsecure': '1',
        'pinSHA256': 'vmess-pin',
        'disableSNI': '1',
        'ech': 'ech-config',
        'dialer-proxy': 'Front',
        'packetEncoding': 'xudp',
        'globalPadding': true,
        'authenticatedLength': true,
        'headers': <String, String>{'X-Test': '1'},
      },
    )))}';
    final Map<String, String> links = <String, String>{
      'shadowsocks': 'ss://$ssUserInfo@ss.example.com:8388/'
          '?plugin=${Uri.encodeQueryComponent('obfs-local;obfs=http;obfs-host=cdn.example.com')}'
          '#SS%20Node',
      'vmess': vmessLink,
      'vless': 'vless://$_uuid@vless.example.com:443'
          '?encryption=none&security=tls&sni=sni.example.com&fp=firefox'
          '&alpn=h2&allowInsecure=0&pinSHA256=vless-pin&disableSNI=1'
          '&ech=ech-config&dialer-proxy=Front&packetEncoding=xudp'
          '&type=ws&path=${Uri.encodeQueryComponent('/ws?ed=1024')}'
          '&host=cdn.example.com'
          '&headers=${Uri.encodeQueryComponent('{"X-Test":"1"}')}'
          '#VLESS%20Node',
      'trojan': 'trojan://trojan-pw@trojan.example.com:443'
          '?sni=sni.example.com&allowInsecure=1&alpn=h2&fp=chrome'
          '&pinSHA256=trojan-pin&disableSNI=1&type=http&path=/h'
          '&host=a.example.com,b.example.com'
          '&headers=${Uri.encodeQueryComponent('{"X-Test":"1"}')}'
          '#Trojan%20Node',
      'hysteria2': 'hysteria2://hy2-pw@hy2.example.com:443'
          '?sni=sni.example.com&insecure=1&obfs=salamander'
          '&obfs-password=obfs-pw&mport=20000-30000,40000-50000'
          '&up=50&down=200&alpn=h3&fp=chrome&pinSHA256=hy2-pin'
          '&disable_sni=1#HY2%20Node',
      'tuic': 'tuic://$_uuid:tuic-pw@tuic.example.com:443'
          '?sni=sni.example.com&congestion_control=cubic'
          '&udp_relay_mode=quic&alpn=h3&allow_insecure=0'
          '&pinSHA256=tuic-pin&fp=chrome&disable_sni=1#TUIC%20Node',
      'anytls': 'anytls://any-pw@any.example.com:443'
          '?sni=sni.example.com&insecure=1&alpn=h2&fp=safari'
          '&pinSHA256=any-pin&disableSNI=1#AnyTLS%20Node',
      'socks': 'socks5://user:socks-pw@socks.example.com:1080'
          '#SOCKS%20Node',
      'https': 'https://user:https-pw@https.example.com:8443'
          '?sni=sni.example.com&allowInsecure=1&alpn=h2&fp=chrome'
          '&pinSHA256=https-pin&disableSNI=1#HTTPS%20Node',
      // Legacy tenth protocol, covered the same way.
      'hysteria': 'hysteria://hy.example.com:443'
          '?auth=hy-pw&peer=sni.example.com&insecure=1&upmbps=50'
          '&downmbps=200&obfs=obfs-pw&alpn=h3&fp=chrome'
          '&pinSHA256=hy-pin&disableSNI=1#HY%20Node',
    };

    for (final MapEntry<String, String> entry in links.entries) {
      test(entry.key, () {
        final ProxyNode first = parseShareLink(entry.value);
        final ProxyNode second = _linkRoundTrip(first);
        // A second export is stable too.
        _expectSameNode(second, parseShareLink(shareLinkOf(second)));
      });
    }

    test('https scheme and TLS params survive export', () {
      final ProxyNode first = parseShareLink(links['https']!);
      expect(first.protocol, ProxyProtocol.http);
      expect(first.optionBool('tls'), isTrue);
      final String exported = shareLinkOf(first);
      expect(exported, startsWith('https://'));
      expect(exported, contains('pinSHA256=https-pin'));
      expect(exported, contains('disableSNI=1'));
    });

    test('vmess insecure/pin survive export', () {
      final ProxyNode first = parseShareLink(vmessLink);
      expect(first.optionBool('insecure'), isTrue);
      expect(first.optionString('certPinSha256'), 'vmess-pin');
      final ProxyNode back = parseShareLink(shareLinkOf(first));
      expect(back.optionBool('insecure'), isTrue);
      expect(back.optionString('certPinSha256'), 'vmess-pin');
      expect(back.optionBool('disableSni'), isTrue);
    });

    test('tuic disableSNI survives export', () {
      final ProxyNode first = parseShareLink(links['tuic']!);
      expect(first.optionBool('disableSni'), isTrue);
      expect(shareLinkOf(first), contains('disableSNI=1'));
      expect(
          parseShareLink(shareLinkOf(first)).optionBool('disableSni'), isTrue);
      // Explicit allow_insecure=0 is kept, not dropped to absent.
      expect(first.options['insecure'], isFalse);
      expect(parseShareLink(shareLinkOf(first)).options['insecure'], isFalse);
    });

    test('hy2 host-range hopping exports as mport', () {
      final ProxyNode first = parseShareLink(
        'hysteria2://pw@hy2.example.com:20000-30000,8443'
        '?sni=sni.example.com#HY2',
      );
      expect(first.port, 20000);
      expect(
          first.options['serverPorts'], <String>['20000:30000', '8443:8443']);
      final String exported = shareLinkOf(first);
      expect(exported, contains('@hy2.example.com:20000?'));
      expect(exported, contains('mport=20000-30000%2C8443'));
      final ProxyNode back = parseShareLink(exported);
      expect(back.port, 20000);
      expect(back.options['serverPorts'], first.options['serverPorts']);
    });
  });

  group('direct rich nodes export -> re-import', () {
    test('vless xhttp + encryption', () {
      final ProxyNode node = _node(
        ProxyProtocol.vless,
        <String, dynamic>{
          'tls': true,
          'security': 'tls',
          'sni': 'sni.example.com',
          'vlessEncryption': 'mlkem768x25519plus.native.0rtt.key',
          'transportType': 'xhttp',
          'xhttpPath': '/xh',
          'xhttpHost': 'cdn.example.com',
          'xhttpMode': 'packet-up',
          'xhttpExtra': <String, dynamic>{'xPaddingBytes': '100-1000'},
          'xhttpHeaders': <String, String>{'X-Test': '1'},
        },
        uuid: _uuid,
        password: null,
      );
      final ProxyNode back = _linkRoundTrip(
        node.copyWith(
          options: <String, dynamic>{
            ...node.options,
            // The link form of extra is its JSON text.
            'xhttpExtra': jsonEncode(node.options['xhttpExtra']),
          },
        ),
      );
      expect(back.optionString('xhttpMode'), 'packet-up');
    });

    test('vmess http transport, explicit insecure=false, pin', () {
      _linkRoundTrip(_node(
        ProxyProtocol.vmess,
        <String, dynamic>{
          'security': 'auto',
          'alterId': 0,
          'tls': true,
          'sni': 'sni.example.com',
          'insecure': false,
          'certPinSha256': 'vmess-pin',
          'transportType': 'http',
          'httpPath': '/h',
          'httpHost': 'a.example.com',
          'httpHosts': <String>['a.example.com', 'b.example.com'],
          'httpHeaders': <String, String>{'X-Test': '1'},
        },
        uuid: _uuid,
        password: null,
      ));
    });

    test('vmess grpc', () {
      _linkRoundTrip(_node(
        ProxyProtocol.vmess,
        <String, dynamic>{
          'security': 'auto',
          'alterId': 0,
          'tls': true,
          'transportType': 'grpc',
          'grpcServiceName': 'GunService',
        },
        uuid: _uuid,
        password: null,
      ));
    });

    test('shadowsocks shadow-tls plugin form', () {
      final ProxyNode node = _node(
        ProxyProtocol.shadowsocks,
        <String, dynamic>{
          'shadowTlsHost': 'www.example.com',
          'shadowTlsPassword': 'stls-pw',
          'shadowTlsVersion': 3,
          'dialerProxy': 'Front',
        },
        method: 'aes-256-gcm',
        port: 8388,
      );
      expect(shareLinkOf(node), contains('plugin=shadow-tls'));
      _linkRoundTrip(node);
    });

    test('shadowsocks pluginOpts without plugin', () {
      _linkRoundTrip(_node(
        ProxyProtocol.shadowsocks,
        <String, dynamic>{'plugin': '', 'pluginOpts': 'obfs=http'},
        method: 'aes-256-gcm',
        port: 8388,
      ));
    });

    test('hysteria2 obfs password only + single hopping port + IPv6', () {
      _linkRoundTrip(_node(
        ProxyProtocol.hysteria2,
        <String, dynamic>{
          'tls': true,
          'sni': 'sni.example.com',
          'obfsPassword': 'obfs-pw',
          'serverPorts': <String>['8443:8443'],
          'upMbps': 50,
          'downMbps': 200,
        },
        server: '2001:db8::1',
      ));
    });

    test('trojan reality fields', () {
      _linkRoundTrip(_node(
        ProxyProtocol.trojan,
        <String, dynamic>{
          'tls': true,
          'security': 'reality',
          'sni': 'www.example.com',
          'fingerprint': 'chrome',
          'realityPublicKey': 'PUBKEY',
          'realityShortId': 'ab12',
          'realitySpiderX': '/spider',
        },
      ));
    });

    test('socks4, password-only http, username-only socks', () {
      _linkRoundTrip(_node(
        ProxyProtocol.socks,
        <String, dynamic>{'username': 'user', 'version': '4'},
        port: 1080,
      ));
      final ProxyNode passOnly = _node(
        ProxyProtocol.http,
        <String, dynamic>{},
        port: 8080,
      );
      expect(shareLinkOf(passOnly), contains('://:pw@'));
      _linkRoundTrip(passOnly);
      _linkRoundTrip(_node(
        ProxyProtocol.socks,
        <String, dynamic>{'username': 'user'},
        port: 1080,
        password: null,
      ));
      _linkRoundTrip(_node(
        ProxyProtocol.socks,
        <String, dynamic>{'username': 'user', 'version': '4a'},
        port: 1080,
      ));
    });

    test('single pin list and ech config are not lossy', () {
      // The pin list collapses to the single pin and echEnabled
      // is implied by the config on re-import: same connection
      // behaviour, so no JSON fallback is forced.
      final ProxyNode node = _node(
        ProxyProtocol.tuic,
        <String, dynamic>{
          'tls': true,
          'sni': 'sni.example.com',
          'congestionControl': 'bbr',
          'udpRelayMode': 'native',
          'certPinSha256': 'pin-a',
          'certPinSha256List': <String>['pin-a'],
          'echEnabled': true,
          'echConfig': 'ech-config',
        },
        uuid: _uuid,
      );
      expect(shareLinkLossyFields(node), isEmpty);
      final ProxyNode back = parseShareLink(shareLinkOf(node));
      expect(back.optionString('certPinSha256'), 'pin-a');
      expect(back.optionString('echConfig'), 'ech-config');
    });

    test('manual provenance marker does not force JSON fallback', () {
      final ProxyNode node = _node(
        ProxyProtocol.hysteria2,
        <String, dynamic>{
          'manual': true,
          'tls': true,
          'sni': 'sni.example.com',
          'serverPorts': <String>['20000:30000'],
        },
      );
      expect(shareLinkLossyFields(node), isEmpty);
      expect(shareExportOf(node).kind, ShareExportKind.link);
    });
  });

  group('JSON fallback judgement', () {
    test('wireguard has no link: JSON round-trips losslessly', () {
      final ProxyNode node = ProxyNode(
        id: 'wg-local-id',
        name: 'WG Node',
        protocol: ProxyProtocol.wireguard,
        server: 'wg.example.com',
        port: 51820,
        region: 'JP',
        tags: <String>['selfbuilt'],
        subscriptionId: 'sub-1',
        options: <String, dynamic>{
          'privateKey': 'priv',
          'peerPublicKey': 'peer',
          'preSharedKey': 'psk',
          'localAddress': <String>['172.16.0.2/32', 'fd00::2/128'],
          'reserved': <int>[1, 2, 3],
          'mtu': 1280,
        },
      );
      expect(shareNeedsJsonFallback(node), isTrue);
      expect(shareLinkLossyFields(node),
          containsAll(<String>['privateKey', 'localAddress', 'mtu']));
      // shareLinkOf keeps its old summary form for the current UI.
      expect(shareLinkOf(node), contains('wireguard'));
      final ShareExport export = shareExportOf(node);
      expect(export.isJsonFallback, isTrue);
      expect(export.text, contains('"skylaneNodeVersion": 1'));
      expect(export.text, isNot(contains('wg-local-id')));
      expect(export.text, isNot(contains('sub-1')));
      final ParseResult parsed = parseSubscription(export.text);
      expect(parsed.format, 'skylane-json');
      final ProxyNode back = parsed.nodes.single;
      _expectSameNode(node, back);
      expect(back.region, 'JP');
      expect(back.tags, <String>['selfbuilt']);
      expect(back.subscriptionId, isNull);
      expect(back.id, isNot('wg-local-id'));
    });

    final Map<String, ProxyNode> lossyNodes = <String, ProxyNode>{
      'tlsCertificate': _node(
          ProxyProtocol.vless,
          <String, dynamic>{
            'tls': true,
            'security': 'tls',
            'tlsCertificate': '-----BEGIN CERTIFICATE-----\nabc\n'
                '-----END CERTIFICATE-----',
          },
          uuid: _uuid,
          password: null),
      'certPinSha256List': _node(
          ProxyProtocol.tuic,
          <String, dynamic>{
            'tls': true,
            'congestionControl': 'bbr',
            'udpRelayMode': 'native',
            'certPinSha256': 'pin-a',
            'certPinSha256List': <String>['pin-a', 'pin-b'],
          },
          uuid: _uuid),
      'multiplexEnabled': _node(
          ProxyProtocol.vmess,
          <String, dynamic>{
            'security': 'auto',
            'alterId': 0,
            'multiplexEnabled': false,
          },
          uuid: _uuid,
          password: null),
      'echQueryServerName': _node(ProxyProtocol.trojan, <String, dynamic>{
        'tls': true,
        'echEnabled': true,
        'echQueryServerName': 'ech.example.com',
      }),
      'udp': _node(
          ProxyProtocol.shadowsocks,
          <String, dynamic>{
            'udp': true,
          },
          method: 'aes-256-gcm',
          port: 8388),
      'sni': _node(
          ProxyProtocol.socks,
          <String, dynamic>{
            'username': 'user',
            'tls': true,
            'sni': 'sni.example.com',
          },
          port: 1080),
      'futureOption': _node(
          ProxyProtocol.vless,
          <String, dynamic>{
            'tls': true,
            'security': 'tls',
            'futureOption': 'x',
          },
          uuid: _uuid,
          password: null),
      'transportType': _node(ProxyProtocol.hysteria2, <String, dynamic>{
        'tls': true,
        'transportType': 'ws',
        'wsPath': '/ws',
      }),
    };

    for (final MapEntry<String, ProxyNode> entry in lossyNodes.entries) {
      test('lossy ${entry.key} falls back to JSON', () {
        final ProxyNode node = entry.value;
        expect(shareLinkLossyFields(node), contains(entry.key));
        expect(shareNeedsJsonFallback(node), isTrue);
        final ShareExport export = shareExportOf(node);
        expect(export.isJsonFallback, isTrue);
        expect(export.lossyFields, contains(entry.key));
        final ProxyNode back = parseSubscription(export.text).nodes.single;
        _expectSameNode(node, back);
        expect(back.options, node.options);
      });
    }

    test('malformed SkyLane JSON is reported, not imported', () {
      final ParseResult parsed =
          parseSkyLaneNodeJson('{"skylaneNodeVersion": 1}');
      expect(parsed.nodes, isEmpty);
      expect(parsed.errors, isNotEmpty);
    });
  });
}
