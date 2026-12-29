/// 内核高级特性 tests: every sing-box 1.15 option exposed in
/// 设置→内核高级 is actually consumed by the compiler, defaults
/// reproduce the historical config, and the new protocols
/// (AnyTLS / Hysteria v1 / ShadowTLS-as-detour) parse + compile.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_store.dart';

ProxyNode _vless() => ProxyNode(
      id: 'n1',
      name: 'n1',
      protocol: ProxyProtocol.vless,
      server: 'n1.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true, 'sni': 'n1.example.com'},
    );

Map<String, dynamic> _compile(CompileOptions o, [List<ProxyNode>? nodes]) =>
    compileConfig(defaultProfile(), nodes ?? <ProxyNode>[_vless()], options: o);

Map<String, dynamic> _outbound(Map<String, dynamic> c, String type) =>
    (c['outbounds'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((o) => o['type'] == type);

void main() {
  group('defaults keep historical config', () {
    test('no advanced fields emitted by default', () {
      final c = _compile(const CompileOptions());
      final dns = c['dns'] as Map<String, dynamic>;
      expect(dns.containsKey('client_subnet'), isFalse);
      expect(dns.containsKey('disable_cache'), isFalse);
      expect(dns.containsKey('optimistic'), isFalse);
      final exp = c['experimental'] as Map<String, dynamic>;
      expect(exp.containsKey('clash_api'), isFalse);
      expect((exp['cache_file'] as Map)['enabled'], isTrue);
      expect(_outbound(c, 'vless').containsKey('multiplex'), isFalse);
      expect(_outbound(c, 'vless').containsKey('tcp_fast_open'), isFalse);
    });

    test('settings defaults + old JSON', () {
      final s = AppSettings();
      expect(s.clashApiEnabled, isFalse);
      expect(s.cacheFileEnabled, isTrue);
      expect(s.tlsFragment, '');
      final back = AppSettings.fromJson(<String, dynamic>{});
      expect(back.dnsEcsSubnet, '');
      expect(back.socksInboundPort, 0);
      final rt = AppSettings.fromJson(
          AppSettings(clashApiEnabled: true, tlsFragment: 'record').toJson());
      expect(rt.clashApiEnabled, isTrue);
      expect(rt.tlsFragment, 'record');
    });
  });

  group('DNS advanced', () {
    test('ecs/cache/optimistic/timeout/reverse mapping emitted', () {
      final c = _compile(const CompileOptions(
        dnsEcsSubnet: '203.0.113.0/24',
        dnsCacheCapacity: 4096,
        dnsOptimisticCache: true,
        dnsQueryTimeoutSeconds: 5,
        dnsReverseMapping: true,
      ));
      final dns = c['dns'] as Map<String, dynamic>;
      expect(dns['client_subnet'], '203.0.113.0/24');
      expect(dns['cache_capacity'], 4096);
      expect(dns['optimistic'], isTrue);
      expect(dns['timeout'], '5s');
      expect(dns['reverse_mapping'], isTrue);
    });

    test('invalid ECS dropped, disable wins over optimistic', () {
      final c = _compile(const CompileOptions(
        dnsEcsSubnet: 'not-an-ip',
        dnsDisableCache: true,
        dnsOptimisticCache: true,
        dnsCacheCapacity: 512,
      ));
      final dns = c['dns'] as Map<String, dynamic>;
      expect(dns.containsKey('client_subnet'), isFalse);
      expect(dns['disable_cache'], isTrue);
      expect(dns.containsKey('optimistic'), isFalse);
      expect(dns.containsKey('cache_capacity'), isFalse);
    });
  });

  group('experimental', () {
    test('cache_file off + store_dns, clash_api loopback', () {
      final c = _compile(const CompileOptions(
        cacheFileEnabled: false,
        cacheStoreDns: true,
        clashApiEnabled: true,
        clashApiPort: 19090,
        clashApiSecret: 's3cret',
      ));
      final exp = c['experimental'] as Map<String, dynamic>;
      expect((exp['cache_file'] as Map)['enabled'], isFalse);
      // store_dns depends on cache_file: not emitted while disabled.
      expect((exp['cache_file'] as Map).containsKey('store_dns'), isFalse);
      final api = exp['clash_api'] as Map<String, dynamic>;
      expect(api['external_controller'], '127.0.0.1:19090');
      expect(api['secret'], 's3cret');
      expect(api['default_mode'], 'rule');
    });
  });

  group('dial / multiplex / tls fragment', () {
    test('multiplex + brutal + dial fields + fragment method', () {
      final c = _compile(const CompileOptions(
        multiplexEnabled: true,
        multiplexProtocol: 'smux',
        brutalUpMbps: 50,
        brutalDownMbps: 100,
        tcpFastOpen: true,
        udpFragment: true,
        connectTimeoutSeconds: 8,
        tlsFragment: 'record',
        networkStrategy: 'hybrid',
        sniffTimeoutMs: 500,
      ));
      final o = _outbound(c, 'vless');
      final mux = o['multiplex'] as Map<String, dynamic>;
      expect(mux['protocol'], 'smux');
      expect((mux['brutal'] as Map)['up_mbps'], 50);
      expect(o['tcp_fast_open'], isTrue);
      expect(o['udp_fragment'], isTrue);
      expect(o['connect_timeout'], '8s');
      expect((o['tls'] as Map)['fragment'], 'record');
      expect((c['route'] as Map)['default_network_strategy'], 'hybrid');
      final sniff = ((c['route'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((r) => r['action'] == 'sniff');
      expect(sniff['timeout'], '500ms');
    });

    test('extra socks/http inbounds, port conflicts skipped', () {
      final c = _compile(
          const CompileOptions(socksInboundPort: 1080, httpInboundPort: 1080));
      final types = (c['inbounds'] as List)
          .cast<Map<String, dynamic>>()
          .map((i) => i['type'])
          .toList();
      expect(types, contains('socks'));
      expect(types, isNot(contains('http')));
    });
  });

  group('new protocols', () {
    test('anytls link parses, compiles with TLS, no tcp_fast_open', () {
      final node = parseShareLink(
          'anytls://pw123@a.example.com:8443?sni=a.example.com#Any');
      expect(node.protocol, ProxyProtocol.anytls);
      final c =
          _compile(const CompileOptions(tcpFastOpen: true), <ProxyNode>[node]);
      final o = _outbound(c, 'anytls');
      expect(o['password'], 'pw123');
      expect((o['tls'] as Map)['enabled'], isTrue);
      expect(o.containsKey('tcp_fast_open'), isFalse);
    });

    test('hysteria v1 link + clash type, required bandwidth default', () {
      final node = parseShareLink(
          'hysteria://h.example.com:443?auth=tok&peer=h.example.com&upmbps=20#Hy');
      expect(node.protocol, ProxyProtocol.hysteria);
      final o = _outbound(_compile(const CompileOptions(), [node]), 'hysteria');
      expect(o['auth_str'], 'tok');
      expect(o['up_mbps'], 20);
      expect(o['down_mbps'], 100);
      expect(ProxyProtocol.fromWire('hysteria'), ProxyProtocol.hysteria);
      expect(ProxyProtocol.fromWire('hy2'), ProxyProtocol.hysteria2);
    });

    test('clash ss shadow-tls plugin compiles to detour layer', () {
      final result = parseSubscription('''
proxies:
  - name: SS-ST
    type: ss
    server: s.example.com
    port: 8443
    cipher: 2022-blake3-aes-128-gcm
    password: "AAAAAAAAAAAAAAAAAAAAAA=="
    plugin: shadow-tls
    plugin-opts:
      host: www.microsoft.com
      password: stpw
      version: 3
''');
      expect(result.nodes, hasLength(1));
      final c = _compile(const CompileOptions(), result.nodes);
      final ss = _outbound(c, 'shadowsocks');
      expect(ss['detour'], startsWith('shadowtls-'));
      expect(ss.containsKey('plugin'), isFalse);
      final st = _outbound(c, 'shadowtls');
      expect(st['version'], 3);
      expect(st['password'], 'stpw');
      expect((st['tls'] as Map)['server_name'], 'www.microsoft.com');
    });
  });
}
