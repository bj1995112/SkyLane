import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/subscription_service.dart';

ProxyNode _node({
  String id = 'n1',
  String name = '香港 01',
  ProxyProtocol protocol = ProxyProtocol.vless,
  String server = 'hk.example.com',
  int port = 443,
  String? uuid = '11111111-1111-1111-1111-111111111111',
  String? password,
  String? method,
  Map<String, dynamic> options = const <String, dynamic>{},
}) {
  return ProxyNode(
    id: id,
    name: name,
    protocol: protocol,
    server: server,
    port: port,
    uuid: uuid,
    password: password,
    method: method,
    options: Map<String, dynamic>.of(options),
  );
}

void main() {
  group('keepAllImportedNodes never de-dupes', () {
    test('truly identical endpoints all kept', () {
      final List<ProxyNode> kept = keepAllImportedNodes(<ProxyNode>[
        _node(),
        _node(id: 'n2', name: '香港 01 副本'),
        _node(),
      ]);
      // Config fully identical: still kept, names/ids uniquified.
      expect(kept, hasLength(3));
      expect(kept.map((ProxyNode n) => n.id).toSet(), hasLength(3));
      expect(kept.map((ProxyNode n) => n.name).toSet(), hasLength(3));
    });

    test('same server:port+uuid differing transport all kept', () {
      final List<ProxyNode> kept = keepAllImportedNodes(<ProxyNode>[
        _node(id: 'a', options: const {'tls': true, 'sni': 'a.com'}),
        _node(
          id: 'b',
          options: const {
            'tls': true,
            'sni': 'a.com',
            'transportType': 'ws',
            'wsPath': '/ws',
            'wsHost': 'a.com',
          },
        ),
        _node(
          id: 'c',
          options: const {
            'tls': true,
            'sni': 'a.com',
            'transportType': 'grpc',
            'grpcServiceName': 'svc',
          },
        ),
        _node(
          id: 'd',
          options: const {
            'tls': true,
            'sni': 'b.com',
            'realityPublicKey': 'pk',
            'realityShortId': 'ab',
            'flow': 'xtls-rprx-vision',
          },
        ),
      ]);
      expect(kept, hasLength(4));
      // Same display name: numeric suffixes keep them tellable apart.
      expect(
        kept.map((ProxyNode n) => n.name).toList(),
        <String>['香港 01', '香港 01 2', '香港 01 3', '香港 01 4'],
      );
    });

    test('same server differing port / protocol / credential kept', () {
      final List<ProxyNode> kept = keepAllImportedNodes(<ProxyNode>[
        _node(id: 'a'),
        _node(id: 'b', port: 8443),
        _node(id: 'c', uuid: '22222222-2222-2222-2222-222222222222'),
        _node(
          id: 'd',
          protocol: ProxyProtocol.trojan,
          uuid: null,
          password: 'secret',
        ),
        _node(
          id: 'e',
          protocol: ProxyProtocol.shadowsocks,
          uuid: null,
          password: 'secret',
          method: 'aes-256-gcm',
        ),
        _node(
          id: 'f',
          protocol: ProxyProtocol.shadowsocks,
          uuid: null,
          password: 'secret',
          method: 'aes-256-gcm',
          options: const {'plugin': 'obfs-local', 'pluginOpts': 'obfs=http'},
        ),
      ]);
      expect(kept, hasLength(6));
    });

    test('absent-equivalent options still kept (no de-dupe)', () {
      final List<ProxyNode> kept = keepAllImportedNodes(<ProxyNode>[
        _node(id: 'a'),
        _node(
          id: 'b',
          server: 'HK.example.com.',
          options: const {
            'tls': false,
            'sni': '',
            'transportType': 'tcp',
            'manual': true,
          },
        ),
      ]);
      expect(kept, hasLength(2));
      expect(kept.map((ProxyNode n) => n.id).toSet(), hasLength(2));
    });

    test('colliding parser ids uniquified, nodes kept', () {
      // Clash/sing-box ids hash only name@server:port, so distinct
      // nodes can share an id; the compiler de-dupes by id.
      final List<ProxyNode> kept = keepAllImportedNodes(<ProxyNode>[
        _node(id: 'same', options: const {'sni': 'a.com', 'tls': true}),
        _node(id: 'same', options: const {'sni': 'b.com', 'tls': true}),
      ]);
      expect(kept, hasLength(2));
      expect(kept.map((ProxyNode n) => n.id).toSet(), hasLength(2));
    });

    test('parsed links: exact repeat and different ws path all kept', () {
      const String base =
          'vless://11111111-1111-1111-1111-111111111111@hk.example.com:443'
          '?security=tls&sni=hk.example.com&type=ws';
      final ParseResult parsed = parseSubscription(
        '$base&path=%2Fa#HK-A\n$base&path=%2Fb#HK-B\n$base&path=%2Fa#HK-A2',
      );
      final List<ProxyNode> kept = keepAllImportedNodes(parsed.nodes);
      // HK-A2 is an exact repeat of HK-A and HK-B differs only by
      // ws path: all three kept, ids uniquified.
      expect(kept, hasLength(3));
      expect(kept.map((ProxyNode n) => n.id).toSet(), hasLength(3));
    });
  });
}
