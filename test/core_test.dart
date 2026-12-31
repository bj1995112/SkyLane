/// Core engine tests (route D): models, parsers, compiler, presets.
///
/// Run with `flutter test`. No platform channels involved.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';

String b64(String input) => base64.encode(utf8.encode(input));

ProxyNode sampleNode(String id, String name, {String? region}) {
  return ProxyNode(
    id: id,
    name: name,
    protocol: ProxyProtocol.vless,
    server: 'example.com',
    port: 443,
    uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    region: region,
    options: <String, dynamic>{
      'tls': true,
      'sni': 'example.com',
      'flow': 'xtls-rprx-vision',
      'realityPublicKey': 'test-public-key',
      'realityShortId': 'abcd',
      'fingerprint': 'chrome',
    },
  );
}

void main() {
  group('share link parsers', () {
    test('ss SIP002 base64 userinfo', () {
      final link =
          'ss://${b64('aes-256-gcm:secret')}@hk.example.com:8388#HK%20Node';
      final node = parseShareLink(link);
      expect(node.protocol, ProxyProtocol.shadowsocks);
      expect(node.method, 'aes-256-gcm');
      expect(node.password, 'secret');
      expect(node.server, 'hk.example.com');
      expect(node.port, 8388);
      expect(node.name, 'HK Node');
      expect(node.region, 'HK');
    });

    test('ss plain userinfo with plugin', () {
      final node = parseShareLink(
        'ss://chacha20-ietf-poly1305:p%40ss@1.2.3.4:443'
        '?plugin=obfs-local%3Bobfs%3Dhttp%3Bobfs-host%3Dcdn.example.com'
        '#plain',
      );
      expect(node.method, 'chacha20-ietf-poly1305');
      expect(node.password, 'p@ss');
      expect(node.options['plugin'], 'obfs-local');
      expect(node.options['pluginOpts'], contains('obfs=http'));
    });

    test('ss legacy whole-link base64', () {
      final node = parseShareLink(
        'ss://${b64('aes-128-gcm:pw@10.0.0.1:1080')}#legacy',
      );
      expect(node.server, '10.0.0.1');
      expect(node.port, 1080);
      expect(node.password, 'pw');
    });

    test('vmess base64 JSON with ws+tls', () {
      final payload = jsonEncode(<String, dynamic>{
        'v': '2',
        'ps': 'JP vmess',
        'add': 'jp.example.com',
        'port': '443',
        'id': 'bf000d23-0752-40b4-affe-68f7707a9661',
        'aid': '0',
        'scy': 'auto',
        'net': 'ws',
        'type': 'none',
        'host': 'cdn.example.com',
        'path': '/ws',
        'tls': 'tls',
        'sni': 'jp.example.com',
      });
      final node = parseShareLink('vmess://${b64(payload)}');
      expect(node.protocol, ProxyProtocol.vmess);
      expect(node.name, 'JP vmess');
      expect(node.region, 'JP');
      expect(node.options['transportType'], 'ws');
      expect(node.options['wsPath'], '/ws');
      expect(node.options['wsHost'], 'cdn.example.com');
      expect(node.options['tls'], isTrue);
    });

    test('vless reality', () {
      final node = parseShareLink(
        'vless://bf000d23-0752-40b4-affe-68f7707a9661@us.example.com:443'
        '?security=reality&pbk=PUBKEY&sid=ab12&fp=chrome'
        '&sni=www.microsoft.com&flow=xtls-rprx-vision&type=tcp#US%201',
      );
      expect(node.protocol, ProxyProtocol.vless);
      expect(node.uuid, 'bf000d23-0752-40b4-affe-68f7707a9661');
      expect(node.options['realityPublicKey'], 'PUBKEY');
      expect(node.options['realityShortId'], 'ab12');
      expect(node.options['flow'], 'xtls-rprx-vision');
      expect(node.region, 'US');
    });

    test('trojan with ws', () {
      final node = parseShareLink(
        'trojan://pw123@sg.example.com:443?sni=sg.example.com'
        '&type=ws&host=cdn.example.com&path=%2Ftrojan#SG',
      );
      expect(node.protocol, ProxyProtocol.trojan);
      expect(node.password, 'pw123');
      expect(node.options['tls'], isTrue);
      expect(node.options['transportType'], 'ws');
    });

    test('hysteria2 with obfs and port hopping', () {
      final node = parseShareLink(
        'hysteria2://pw@hy.example.com:20000-30000'
        '?sni=hy.example.com&insecure=1&obfs=salamander'
        '&obfs-password=obfspw&up=50&down=100#HY2',
      );
      expect(node.protocol, ProxyProtocol.hysteria2);
      expect(node.port, 20000);
      expect(node.options['serverPorts'], <String>['20000:30000']);
      expect(node.options['obfsType'], 'salamander');
      expect(node.options['insecure'], isTrue);
      expect(node.options['upMbps'], 50);
    });

    test('tuic', () {
      final node = parseShareLink(
        'tuic://bf000d23-0752-40b4-affe-68f7707a9661:pw@tu.example.com:443'
        '?sni=tu.example.com&congestion_control=bbr#TUIC',
      );
      expect(node.protocol, ProxyProtocol.tuic);
      expect(node.password, 'pw');
      expect(node.options['congestionControl'], 'bbr');
    });

    test('bad lines are skipped, good lines survive', () {
      final result = parseShareLinks(
        'not-a-link\n'
        'ss://${b64('aes-256-gcm:pw')}@a.example.com:8388#ok\n'
        'unknown://whatever\n',
      );
      expect(result.nodes, hasLength(1));
      expect(result.errors, hasLength(2));
    });

    test('whole-body base64 subscription is auto-detected', () {
      final body = b64(
        'trojan://pw@a.example.com:443#A\n'
        'trojan://pw@b.example.com:443#B\n',
      );
      final result = parseSubscription(body);
      expect(result.format, 'base64-links');
      expect(result.nodes, hasLength(2));
    });

    test('base64 tolerance: urlsafe alphabet and missing padding', () {
      final encoded =
          base64Url.encode(utf8.encode('aes-256-gcm:pw?>')).replaceAll('=', '');
      final node = parseShareLink('ss://$encoded@a.example.com:8388#x');
      expect(node.password, 'pw?>');
    });
  });

  group('clash yaml parser', () {
    const yaml = '''
mixed-port: 7890
proxies:
  - name: HK SS
    type: ss
    server: hk.example.com
    port: 8388
    cipher: aes-256-gcm
    password: secret
  - name: JP VLESS
    type: vless
    server: jp.example.com
    port: 443
    uuid: bf000d23-0752-40b4-affe-68f7707a9661
    tls: true
    servername: jp.example.com
    flow: xtls-rprx-vision
    client-fingerprint: chrome
    reality-opts:
      public-key: PUBKEY
      short-id: ab12
  - name: US VMess WS
    type: vmess
    server: us.example.com
    port: 443
    uuid: bf000d23-0752-40b4-affe-68f7707a9661
    alterId: 0
    cipher: auto
    tls: true
    network: ws
    ws-opts:
      path: /ws
      headers:
        Host: cdn.example.com
  - name: broken
    type: nosuchprotocol
    server: x.example.com
    port: 1
rules:
  - MATCH,DIRECT
''';

    test('proxies convert, unknown type skipped', () {
      final result = parseSubscription(yaml);
      expect(result.format, 'clash-yaml');
      expect(result.nodes, hasLength(3));
      expect(result.errors, hasLength(1));

      final ss = result.nodes[0];
      expect(ss.protocol, ProxyProtocol.shadowsocks);
      expect(ss.method, 'aes-256-gcm');
      expect(ss.region, 'HK');

      final vless = result.nodes[1];
      expect(vless.options['realityPublicKey'], 'PUBKEY');
      expect(vless.options['fingerprint'], 'chrome');

      final vmess = result.nodes[2];
      expect(vmess.options['transportType'], 'ws');
      expect(vmess.options['wsHost'], 'cdn.example.com');
    });
  });

  group('sing-box json parser', () {
    test('outbounds convert, structural entries skipped', () {
      final config = jsonEncode(<String, dynamic>{
        'outbounds': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'selector',
            'tag': '兜底池',
            'outbounds': <String>['node-a'],
          },
          <String, dynamic>{
            'type': 'hysteria2',
            'tag': 'node-a',
            'server': 'hy.example.com',
            'server_port': 443,
            'password': 'pw',
            'obfs': <String, dynamic>{
              'type': 'salamander',
              'password': 'obfs',
            },
            'tls': <String, dynamic>{
              'enabled': true,
              'server_name': 'hy.example.com',
            },
          },
          <String, dynamic>{'type': 'direct', 'tag': 'direct'},
        ],
      });
      final result = parseSubscription(config);
      expect(result.format, 'singbox-json');
      expect(result.nodes, hasLength(1));
      expect(result.nodes.single.protocol, ProxyProtocol.hysteria2);
      expect(result.nodes.single.options['obfsType'], 'salamander');
      expect(result.nodes.single.options['sni'], 'hy.example.com');
    });
  });

  group('model JSON round-trip', () {
    test('default Proxy pool migrates to 兜底池, custom name kept', () {
      expect(
          ExitPool.fromJson(<String, dynamic>{
            'id': 'pool-proxy',
            'name': 'Proxy',
          }).name,
          '兜底池');
      expect(
          ExitPool.fromJson(<String, dynamic>{
            'id': 'pool-proxy',
            'name': 'Proxy',
            'customName': true,
          }).name,
          'Proxy');
      expect(
          ExitPool.fromJson(<String, dynamic>{
            'id': 'pool-proxy',
            'name': '我的出口',
            'customName': true,
          }).name,
          '我的出口');
    });

    test('profile survives toJson/fromJson', () {
      final original = recommendedProfile();
      final restored = RoutingProfile.fromJson(
        jsonDecode(jsonEncode(original.toJson())) as Map<String, dynamic>,
      );
      expect(restored.id, original.id);
      expect(restored.policies, hasLength(original.policies.length));
      expect(restored.ruleSets, hasLength(original.ruleSets.length));
      expect(restored.policies.first.action.type, FlowActionType.reject);
      expect(restored.dns.fakeIpEnabled, isTrue);
      expect(restored.finalPoolId, 'pool-proxy');
    });

    test('node and subscription survive round-trip', () {
      final sub = Subscription(
        id: 'sub-1',
        name: 'Airport',
        url: 'https://example.com/sub',
        nodes: <ProxyNode>[sampleNode('n1', 'HK 01', region: 'HK')],
      );
      final restored = Subscription.fromJson(
        jsonDecode(jsonEncode(sub.toJson())) as Map<String, dynamic>,
      );
      expect(restored.nodes.single.region, 'HK');
      expect(
          restored.nodes.single.options['realityPublicKey'], 'test-public-key');
    });
  });

  group('compiler', () {
    final nodes = <ProxyNode>[
      sampleNode('n1', 'HK 01', region: 'HK'),
      sampleNode('n2', 'JP 01', region: 'JP'),
    ];

    test('recommended profile structure', () {
      final config = compileConfig(recommendedProfile(), nodes);

      // Top-level sections.
      expect(
          config.keys,
          containsAll(<String>[
            'log',
            'dns',
            'inbounds',
            'outbounds',
            'route',
            'experimental'
          ]));

      // Inbounds: tun + mixed 7890.
      final inbounds = config['inbounds'] as List<dynamic>;
      final types = inbounds.map((e) => (e as Map)['type']).toList();
      expect(types, containsAll(<String>['tun', 'mixed']));
      final mixed = inbounds.firstWhere(
        (e) => (e as Map)['type'] == 'mixed',
      ) as Map;
      expect(mixed['listen_port'], 7890);

      // Outbounds: pool urltest + nodes + direct (no block/dns: removed in 1.13).
      final outbounds =
          (config['outbounds'] as List<dynamic>).cast<Map<String, dynamic>>();
      final byTag = <String, Map<String, dynamic>>{
        for (final o in outbounds) o['tag'] as String: o,
      };
      expect(byTag['兜底池']?['type'], 'urltest');
      expect(byTag['兜底池']?['outbounds'],
          containsAll(<String>['HK 01', 'JP 01']));
      expect(byTag['direct']?['type'], 'direct');
      expect(byTag.containsKey('block'), isFalse);
      expect(byTag.containsKey('dns-out'), isFalse);

      // VLESS node fields incl. REALITY.
      final vless = byTag['HK 01']!;
      expect(vless['type'], 'vless');
      expect(vless['uuid'], isNotEmpty);
      expect(vless['flow'], 'xtls-rprx-vision');
      final tls = vless['tls'] as Map<String, dynamic>;
      expect((tls['reality'] as Map)['public_key'], 'test-public-key');
      expect((tls['utls'] as Map)['fingerprint'], 'chrome');

      // Route: sniff, per-pool probe (auth_user) pins, hijack-dns,
      // private-direct, then policies in order (ads reject before
      // CN direct), final = Proxy pool.
      final route = config['route'] as Map<String, dynamic>;
      expect(route['final'], '兜底池');
      final rules =
          (route['rules'] as List<dynamic>).cast<Map<String, dynamic>>();
      expect(rules[0]['action'], 'sniff');
      final int hijackIndex =
          rules.indexWhere((r) => r['action'] == 'hijack-dns');
      expect(hijackIndex, greaterThan(1));
      expect(
        rules.sublist(1, hijackIndex).every((r) => r.containsKey('auth_user')),
        isTrue,
      );
      // Hard-coded-resolver apps: hijack by port too.
      expect(rules[hijackIndex + 1]['action'], 'hijack-dns');
      expect(rules[hijackIndex + 1]['port'], <int>[53]);
      // Private DNS (DoT) cannot be hijacked: rejected.
      expect(rules[hijackIndex + 2]['action'], 'reject');
      expect(rules[hijackIndex + 2]['port'], <int>[853]);
      expect(rules[hijackIndex + 3]['ip_is_private'], isTrue);

      int indexOfRuleSet(String tag) => rules.indexWhere(
            (r) =>
                r['rule_set'] is List && (r['rule_set'] as List).contains(tag),
          );
      final adsIndex = indexOfRuleSet('geosite-category-ads-all');
      final aiIndex = indexOfRuleSet('geosite-openai');
      final cnIndex = indexOfRuleSet('geosite-cn');
      expect(adsIndex, greaterThan(3));
      expect(rules[adsIndex]['action'], 'reject');
      // CN direct before every proxy category: broad categories
      // must not claim domestic traffic first.
      expect(cnIndex, greaterThan(adsIndex));
      expect(rules[cnIndex]['outbound'], 'direct');
      expect(aiIndex, greaterThan(cnIndex));
      // AI binds its purpose pool, not the catch-all.
      expect(rules[aiIndex]['outbound'], 'AI池');

      // Rule-set definitions are remote .srs with update interval.
      final ruleSets =
          (route['rule_set'] as List<dynamic>).cast<Map<String, dynamic>>();
      expect(ruleSets, isNotEmpty);
      for (final rs in ruleSets) {
        expect(rs['type'], 'remote');
        expect(rs['format'], 'binary');
        expect(rs['url'], endsWith('.srs'));
        expect(rs['update_interval'], '168h');
      }

      // DNS: typed servers + fakeip + ads reject rule.
      final dns = config['dns'] as Map<String, dynamic>;
      final servers =
          (dns['servers'] as List<dynamic>).cast<Map<String, dynamic>>();
      expect(servers.map((s) => s['type']),
          containsAll(<String>['https', 'fakeip']));
      expect(dns['final'], 'dns-remote');

      // No clash_api: control plane is the libbox CommandClient.
      final experimental = config['experimental'] as Map<String, dynamic>;
      expect(experimental.containsKey('clash_api'), isFalse);
      // Profile log level is honored (default info).
      expect((config['log'] as Map)['level'], 'info');
    });

    test('log level capped at info unless verbose; ipv4 dns guard', () {
      final profile = recommendedProfile().copyWith(logLevel: 'debug');
      final capped = compileConfig(profile, nodes);
      expect((capped['log'] as Map)['level'], 'info');
      final verbose = compileConfig(profile, nodes,
          options: const CompileOptions(verboseCoreLogs: true));
      expect((verbose['log'] as Map)['level'], 'debug');

      // prefer_ipv4: CN AAAA goes to FakeIP, never real v6;
      // direct outbound resolves domains prefer_ipv4 (1.15
      // domain_resolver form, domain_strategy was removed).
      final dns = capped['dns'] as Map<String, dynamic>;
      final dnsRules =
          (dns['rules'] as List<dynamic>).cast<Map<String, dynamic>>();
      final aaaa = dnsRules.firstWhere((r) =>
          (r['query_type'] as List?)?.contains('AAAA') == true &&
          r['rule_set'] != null);
      expect(aaaa['server'], 'dns-fake');
      final outbounds =
          (capped['outbounds'] as List<dynamic>).cast<Map<String, dynamic>>();
      final direct = outbounds.firstWhere((o) => o['tag'] == 'direct');
      expect((direct['domain_resolver'] as Map)['strategy'], 'prefer_ipv4');
      final route = capped['route'] as Map<String, dynamic>;
      expect(
          (route['default_domain_resolver'] as Map)['strategy'], 'prefer_ipv4');
    });

    test('domestic direct: dns fallback filter and rule order', () {
      final config = compileConfig(recommendedProfile(), nodes);
      final dns = config['dns'] as Map<String, dynamic>;
      final dnsRules =
          (dns['rules'] as List<dynamic>).cast<Map<String, dynamic>>();

      int idx(bool Function(Map<String, dynamic>) f) => dnsRules.indexWhere(f);
      final cnDirect = idx((r) =>
          r['server'] == 'dns-direct' &&
          r['rule_set'] is List &&
          (r['rule_set'] as List).contains('geosite-cn') &&
          r['match_response'] == null);
      final evaluate = idx((r) => r['action'] == 'evaluate');
      final geoipFallback = idx((r) =>
          r['match_response'] == true &&
          r['rule_set'] is List &&
          (r['rule_set'] as List).contains('geoip-cn'));
      final fake = idx((r) =>
          r['server'] == 'dns-fake' &&
          (r['query_type'] as List?)?.contains('A') == true &&
          r['rule_set'] == null);
      // Known CN names resolve direct without evaluating; unknown
      // names are evaluated against the direct answer and only a
      // CN/private response is handed back real — the rest still
      // get FakeIP. Evaluate must precede its match_response rule.
      expect(cnDirect, greaterThanOrEqualTo(0));
      expect(evaluate, greaterThan(cnDirect));
      expect(dnsRules[evaluate]['server'], 'dns-direct');
      expect(dnsRules[evaluate]['query_type'], <String>['A']);
      expect(geoipFallback, greaterThan(evaluate));
      expect(dnsRules[geoipFallback]['server'], 'dns-direct');
      expect(fake, greaterThan(geoipFallback));

      // Direct mode: no fallback evaluation (nothing to protect).
      final direct = compileConfig(directProfile(), nodes);
      final directRules = ((direct['dns'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>();
      expect(directRules.any((r) => r['action'] == 'evaluate'), isFalse);

      // Mail ports are AND with the suffixes: a bare 993 rule
      // would proxy domestic mail. Exactly one mail rule, a
      // logical-and nesting both matchers.
      final route = config['route'] as Map<String, dynamic>;
      final rules =
          (route['rules'] as List<dynamic>).cast<Map<String, dynamic>>();
      final mailRules = rules.where((r) {
        if (r['type'] != 'logical' || r['mode'] != 'and') return false;
        final subs = (r['rules'] as List).cast<Map<String, dynamic>>();
        return subs.any((s) => (s['port'] as List?)?.contains(993) == true);
      }).toList();
      expect(mailRules, hasLength(1));
      final mailSubs =
          (mailRules.single['rules'] as List).cast<Map<String, dynamic>>();
      expect(
        mailSubs
            .firstWhere((s) => s.containsKey('domain_suffix'))['domain_suffix'],
        contains('gmail.com'),
      );
      expect(mailRules.single['outbound'], '兜底池');

      // Preset order: ads, private, CN, then proxy categories.
      final ids = recommendedProfile().policies.map((p) => p.id).toList();
      expect(ids.indexOf('policy-cn'),
          lessThan(ids.indexOf('policy-communication')));
      expect(ids.indexOf('policy-cn'),
          lessThan(ids.indexOf('policy-entertainment')));
      expect(ids.indexOf('policy-cn'), ids.indexOf('policy-private') + 1);
    });

    test('manual pin over auto pool is a direct node route', () {
      final profile = RoutingProfile(
        id: 'p',
        name: 'manual',
        pools: <ExitPool>[proxyPool()],
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'pol',
            name: 'all',
            flowClass: FlowClass(id: 'c', name: 'all'),
            poolId: 'pool-proxy',
            selectorType: SelectorType.manual,
            selectedNodeId: 'n2',
          ),
        ],
        finalPoolId: 'pool-proxy',
      );
      final config = compileConfig(profile, nodes);
      final outbounds =
          (config['outbounds'] as List<dynamic>).cast<Map<String, dynamic>>();
      // Simple group model: the pool stays auto (final exit),
      // the manual pin is a direct single-node route — no
      // cloned selector group is generated.
      final pool = outbounds.firstWhere((o) => o['tag'] == '兜底池');
      expect(pool['type'], 'urltest');
      expect(
          outbounds.where((o) => (o['tag'] as String).contains('·')), isEmpty);
      final rules = ((config['route'] as Map)['rules'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(rules.any((r) => r['outbound'] == 'JP 01'), isTrue,
          reason: 'route 直指节点 outbound');
    });

    test('empty pool fails closed: reject, never silent direct', () {
      final result = compileConfigWithWarnings(recommendedProfile(), const []);
      final config = result.config;
      final outbounds =
          (config['outbounds'] as List<dynamic>).cast<Map<String, dynamic>>();
      // Empty pool emits no outbound at all; route.final is a
      // syntactic direct tag guarded by the trailing reject.
      expect(outbounds.where((o) => o['tag'] == '兜底池'), isEmpty);
      expect((config['route'] as Map)['final'], 'direct');
      final rules = ((config['route'] as Map)['rules'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(rules.last['action'], 'reject');
      expect(result.warnings.map((w) => w.code), contains('final_pool_empty'));
    });

    test('region-filtered pool only contains matching nodes', () {
      final profile = RoutingProfile(
        id: 'p',
        name: 'region',
        pools: <ExitPool>[
          ExitPool(id: 'pool-hk', name: 'HK Pool', regionFilter: ['HK']),
        ],
        finalPoolId: 'pool-hk',
      );
      final config = compileConfig(profile, nodes);
      final outbounds =
          (config['outbounds'] as List<dynamic>).cast<Map<String, dynamic>>();
      final pool = outbounds.firstWhere((o) => o['tag'] == 'HK Pool');
      expect(pool['outbounds'], <String>['HK 01']);
    });

    test('all preset profiles compile', () {
      for (final preset in presetProfiles()) {
        final config = compileConfig(preset, nodes);
        expect(config['route'], isA<Map<String, dynamic>>());
        // Every referenced rule-set tag must be declared.
        final route = config['route'] as Map<String, dynamic>;
        final declared = (route['rule_set'] as List<dynamic>)
            .map((e) => (e as Map)['tag'])
            .toSet();
        for (final rule in route['rules'] as List<dynamic>) {
          final refs = (rule as Map)['rule_set'];
          if (refs is List) {
            for (final ref in refs) {
              expect(declared, contains(ref),
                  reason: '${preset.name} references undeclared $ref');
            }
          }
        }
      }
    });
  });

  group('no empty-direct detour (runtime FATAL regression)', () {
    test('dns servers never detour to direct', () {
      for (final preset in presetProfiles()) {
        final config = compileConfig(preset, const <ProxyNode>[]);
        final servers =
            (config['dns'] as Map<String, dynamic>)['servers'] as List<dynamic>;
        for (final server in servers) {
          expect((server as Map)['detour'], isNot('direct'),
              reason: '${preset.name} ${server['tag']}');
        }
        final sets = (config['route'] as Map<String, dynamic>)['rule_set']
            as List<dynamic>;
        for (final set in sets) {
          expect(
              ((set as Map)['http_client'] as Map)['detour'], isNot('direct'));
        }
      }
    });
  });
}
