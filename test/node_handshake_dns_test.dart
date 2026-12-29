/// Regression: subscription nodes whose handshake was rejected
/// with HTTP 400 (ws `?ed=` path, h2 ALPN on ws, vision flow on
/// ws) and DNS settings reset by scene/mode switches.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';

Map<String, dynamic> _outbound(
  Map<String, dynamic> config,
  String type,
) =>
    (config['outbounds'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((o) => o['type'] == type);

RoutingProfile _profileWith(ProxyNode node) => RoutingProfile(
      id: 'p',
      name: 'p',
      pools: <ExitPool>[
        ExitPool(id: 'good', name: 'GoodPool', nodeIds: <String>[node.id]),
      ],
      finalPoolId: 'good',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('ws handshake HTTP 400 normalization', () {
    test('clash vless ws: ?ed= path, h2 alpn, vision flow', () {
      final ParseResult result = parseClashYaml('''
proxies:
  - name: JP-01
    type: vless
    server: jp.example.com
    port: 443
    uuid: bf000d23-0752-40b4-affe-68f7707a9661
    tls: true
    servername: jp.example.com
    flow: xtls-rprx-vision
    alpn: [h2, http/1.1]
    network: ws
    ws-opts:
      path: /ws-path?ed=2048
      headers:
        Host: cdn.example.com
''');
      expect(result.nodes, hasLength(1));
      final ProxyNode node = result.nodes.single;
      expect(node.options['wsPath'], '/ws-path');
      expect(node.options['wsMaxEarlyData'], 2048);

      final CompileResult compiled =
          compileConfigWithWarnings(_profileWith(node), <ProxyNode>[node]);
      final Map<String, dynamic> out = _outbound(compiled.config, 'vless');
      expect(out.containsKey('flow'), isFalse);
      expect(
        compiled.warnings.map((w) => w.code),
        contains('node_flow_dropped'),
      );
      final Map<String, dynamic> transport =
          out['transport'] as Map<String, dynamic>;
      expect(transport['path'], '/ws-path');
      expect(transport['max_early_data'], 2048);
      expect((transport['headers'] as Map)['Host'], 'cdn.example.com');
      final Map<String, dynamic> tls = out['tls'] as Map<String, dynamic>;
      expect(tls['alpn'], <String>['http/1.1']);
    });

    test('stored node with ?ed= path compiles clean without re-import', () {
      final ProxyNode node = ProxyNode(
        id: 'n1',
        name: 'JP-01',
        protocol: ProxyProtocol.vless,
        server: 'jp.example.com',
        port: 443,
        uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
        options: <String, dynamic>{
          'tls': true,
          'transportType': 'ws',
          'wsPath': '/abc?ed=1024&x=1',
          'alpn': <String>['h2'],
        },
      );
      final Map<String, dynamic> out = _outbound(
          compileConfig(_profileWith(node), <ProxyNode>[node]), 'vless');
      final Map<String, dynamic> transport =
          out['transport'] as Map<String, dynamic>;
      expect(transport['path'], '/abc?x=1');
      expect(transport['max_early_data'], 1024);
      expect((out['tls'] as Map)['alpn'], <String>['http/1.1']);
    });

    test('share link ws path ?ed= is stripped at parse time', () {
      final ParseResult result = parseSubscription(
        'vless://bf000d23-0752-40b4-affe-68f7707a9661@jp.example.com:443'
        '?security=tls&type=ws&host=cdn.example.com&path=%2Fws%3Fed%3D2048'
        '#JP-01',
      );
      expect(result.nodes, hasLength(1));
      expect(result.nodes.single.options['wsPath'], '/ws');
      expect(result.nodes.single.options['wsMaxEarlyData'], 2048);
    });

    test('reality raw TCP keeps vision flow; grpc keeps h2 alpn', () {
      final ProxyNode reality = ProxyNode(
        id: 'n1',
        name: 'JP-REALITY',
        protocol: ProxyProtocol.vless,
        server: 'jp.example.com',
        port: 443,
        uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
        options: <String, dynamic>{
          'tls': true,
          'flow': 'xtls-rprx-vision',
          'realityPublicKey': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
          'realityShortId': 'abcd',
        },
      );
      final Map<String, dynamic> out = _outbound(
          compileConfig(_profileWith(reality), <ProxyNode>[reality]), 'vless');
      expect(out['flow'], 'xtls-rprx-vision');

      final ProxyNode grpc = ProxyNode(
        id: 'n2',
        name: 'JP-GRPC',
        protocol: ProxyProtocol.vless,
        server: 'jp.example.com',
        port: 443,
        uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
        options: <String, dynamic>{
          'tls': true,
          'transportType': 'grpc',
          'grpcServiceName': 'gun',
          'alpn': <String>['http/1.1'],
        },
      );
      final Map<String, dynamic> grpcOut = _outbound(
          compileConfig(_profileWith(grpc), <ProxyNode>[grpc]), 'vless');
      expect((grpcOut['tls'] as Map)['alpn'], <String>['h2', 'http/1.1']);
    });
  });

  test('clash v2ray-http-upgrade, http-opts, alpn string, packet-encoding', () {
    final ParseResult up = parseClashYaml('''
proxies:
  - name: JP-UP
    type: vless
    server: jp.example.com
    port: 443
    uuid: bf000d23-0752-40b4-affe-68f7707a9661
    tls: true
    alpn: h2,http/1.1
    packet-encoding: xudp
    network: ws
    ws-opts:
      path: /up
      v2ray-http-upgrade: true
      headers:
        Host: cdn.example.com
''');
    final ProxyNode upNode = up.nodes.single;
    expect(upNode.options['transportType'], 'httpupgrade');
    expect(upNode.options['alpn'], <String>['h2', 'http/1.1']);
    expect(upNode.options['packetEncoding'], 'xudp');
    final Map<String, dynamic> upOut = _outbound(
        compileConfig(_profileWith(upNode), <ProxyNode>[upNode]), 'vless');
    expect(upOut['packet_encoding'], 'xudp');
    expect((upOut['tls'] as Map)['alpn'], <String>['http/1.1']);
    final Map<String, dynamic> upTransport =
        upOut['transport'] as Map<String, dynamic>;
    expect(upTransport['type'], 'httpupgrade');
    expect(upTransport['host'], 'cdn.example.com');
    expect(upTransport.containsKey('headers'), isFalse);

    final ParseResult http = parseClashYaml('''
proxies:
  - name: JP-HTTP
    type: vmess
    server: jp.example.com
    port: 443
    uuid: bf000d23-0752-40b4-affe-68f7707a9661
    tls: true
    network: http
    http-opts:
      method: GET
      path: [/h2path]
      headers:
        Host: [cdn.example.com]
''');
    final ProxyNode httpNode = http.nodes.single;
    expect(httpNode.options['httpPath'], '/h2path');
    expect(httpNode.options['httpHost'], 'cdn.example.com');
    final Map<String, dynamic> httpOut = _outbound(
        compileConfig(_profileWith(httpNode), <ProxyNode>[httpNode]), 'vmess');
    // No explicit ALPN: http transport pins h2.
    expect((httpOut['tls'] as Map)['alpn'], <String>['h2']);
  });

  test('ws without explicit alpn pins http/1.1 (uTLS h2 guard)', () {
    final ProxyNode node = ProxyNode(
      id: 'n1',
      name: 'JP-WS',
      protocol: ProxyProtocol.trojan,
      server: 'jp.example.com',
      port: 443,
      password: 'secret',
      options: <String, dynamic>{
        'tls': true,
        'fingerprint': 'chrome',
        'transportType': 'ws',
        'wsPath': '/ws',
      },
    );
    final Map<String, dynamic> out = _outbound(
        compileConfig(_profileWith(node), <ProxyNode>[node]), 'trojan');
    expect((out['tls'] as Map)['alpn'], <String>['http/1.1']);
  });

  test('SNI falls back to ws Host when sni omitted', () {
    final ParseResult result = parseSubscription(
      'vless://bf000d23-0752-40b4-affe-68f7707a9661@1.2.3.4:443'
      '?security=tls&type=ws&host=cdn.example.com&path=%2Fws'
      '#JP-CDN',
    );
    final ProxyNode node = result.nodes.single;
    expect(node.options['tls'], isTrue);
    final Map<String, dynamic> out = _outbound(
        compileConfig(_profileWith(node), <ProxyNode>[node]), 'vless');
    expect((out['tls'] as Map)['server_name'], 'cdn.example.com');
  });

  test('illegal enum values normalized instead of kernel reject', () {
    final ProxyNode node = ProxyNode(
      id: 'n1',
      name: 'JP-ENUM',
      protocol: ProxyProtocol.vless,
      server: 'jp.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: <String, dynamic>{
        'tls': true,
        'flow': 'xtls-rprx-vision-udp443',
        'packetEncoding': 'none',
        'fingerprint': 'none',
        'alpn': <String>['H2'],
      },
    );
    final Map<String, dynamic> out = _outbound(
        compileConfig(_profileWith(node), <ProxyNode>[node]), 'vless');
    expect(out['flow'], 'xtls-rprx-vision');
    expect(out.containsKey('packet_encoding'), isFalse);
    expect((out['tls'] as Map).containsKey('utls'), isFalse);
  });

  test('node-level multiplex wins; vision never multiplexes', () {
    final ProxyNode muxNode = ProxyNode(
      id: 'n1',
      name: 'JP-MUX',
      protocol: ProxyProtocol.vless,
      server: 'jp.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: <String, dynamic>{
        'tls': true,
        'multiplexEnabled': true,
        'multiplexProtocol': 'smux',
      },
    );
    final Map<String, dynamic> out = _outbound(
        compileConfig(_profileWith(muxNode), <ProxyNode>[muxNode]), 'vless');
    expect((out['multiplex'] as Map)['protocol'], 'smux');
  });

  group('DNS settings survive scene/mode switches', () {
    test('built-in scene switch keeps user DNS', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      engine.setNodes(<ProxyNode>[
        ProxyNode(
          id: 'jp1',
          name: 'JP 01',
          protocol: ProxyProtocol.vless,
          server: 'jp.example.com',
          port: 443,
          uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
        ),
      ]);
      const DnsSettings custom = DnsSettings(
        remoteServer: 'cloudflare-dns.com',
        directServer: 'doh.pub',
        strategy: 'ipv4_only',
        fakeIpEnabled: false,
      );
      engine.setProfile(engine.profile.copyWith(dns: custom));
      expect(engine.selectPreset('preset-privacy'), isTrue);
      expect(engine.profile.dns.remoteServer, 'cloudflare-dns.com');
      expect(engine.profile.dns.directServer, 'doh.pub');
      expect(engine.profile.dns.strategy, 'ipv4_only');
      expect(engine.profile.dns.fakeIpEnabled, isFalse);
      // Mode switch (global) likewise.
      expect(engine.selectPreset('preset-global'), isTrue);
      expect(engine.profile.dns.remoteServer, 'cloudflare-dns.com');
    });

    test('scene preview does not promise DNS changes for built-ins', () {
      final RoutingProfile current = minimalProfile().copyWith(
        dns: const DnsSettings(
          remoteServer: 'cloudflare-dns.com',
          strategy: 'ipv4_only',
          fakeIpEnabled: false,
        ),
      );
      final RoutingProfile privacy = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-privacy');
      final List<String> diff = profileDiffLines(current, privacy);
      expect(diff.any((String l) => l.contains('DNS')), isFalse);
      expect(diff.any((String l) => l.contains('FakeIP')), isFalse);
    });
  });
}
