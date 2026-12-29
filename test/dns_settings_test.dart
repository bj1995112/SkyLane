/// DNS 设置合并 tests: true-DoH presets only, plain-DNS IP
/// migration, fallback-filter tri-state + compiler gate, and the
/// single DNS settings drawer rendering its sections.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/settings_page.dart';

ProxyNode _node() => ProxyNode(
      id: 'n1',
      name: 'n1',
      protocol: ProxyProtocol.vless,
      server: 'n1.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true},
    );

List<Map<String, dynamic>> _dnsRules(Map<String, dynamic> config) =>
    ((config['dns'] as Map)['rules'] as List).cast<Map<String, dynamic>>();

Map<String, dynamic> _dnsServer(Map<String, dynamic> config, String tag) =>
    ((config['dns'] as Map)['servers'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((Map<String, dynamic> s) => s['tag'] == tag);

void main() {
  group('DoH presets', () {
    test('domestic default and presets are real DoH hosts, never IPs', () {
      expect(const DnsSettings().directServer, 'dns.alidns.com');
      expect(kDefaultDirectDnsServer, 'dns.alidns.com');
      final ipv4 = RegExp(r'^\d+\.\d+\.\d+\.\d+$');
      for (final (String host, String _) in <(String, String)>[
        ...kRemoteDohPresets,
        ...kDirectDohPresets,
      ]) {
        expect(ipv4.hasMatch(host), isFalse, reason: '$host is not a DoH host');
      }
      // Exact list/order: Ali stays the default first entry, and
      // 114DNS/Baidu stay out (no usable public DoH endpoint).
      expect(
        kDirectDohPresets,
        <(String, String)>[
          ('dns.alidns.com', '阿里 DoH'),
          ('doh.pub', '腾讯 DoH'),
          ('doh.360.cn', '360 DoH'),
          ('doh-pure.onedns.net', 'OneDNS 纯净 DoH'),
        ],
      );
    });

    test('foreign presets contain no domestic provider', () {
      final hosts = kRemoteDohPresets.map(((String, String) p) => p.$1);
      for (final (String host, String _) in kDirectDohPresets) {
        expect(hosts, isNot(contains(host)), reason: host);
      }
    });

    test('plain-DNS IPs normalize to the provider DoH host', () {
      expect(normalizeDohServerHost('223.5.5.5'), 'dns.alidns.com');
      expect(normalizeDohServerHost('223.6.6.6'), 'dns.alidns.com');
      expect(normalizeDohServerHost('119.29.29.29'), 'doh.pub');
      for (final ip in <String>[
        '101.226.4.6',
        '218.30.118.6',
        '123.125.81.6',
        '140.207.198.6',
      ]) {
        expect(normalizeDohServerHost(ip), 'doh.360.cn', reason: ip);
      }
      expect(normalizeDohServerHost('117.50.10.10'), 'doh-pure.onedns.net');
      expect(normalizeDohServerHost('52.80.52.52'), 'doh-pure.onedns.net');
      // Deliberate custom hosts pass through untouched.
      expect(normalizeDohServerHost('doh.example.com'), 'doh.example.com');
      expect(normalizeDohServerHost('1.1.1.1'), '1.1.1.1');
    });

    test('persisted old IP default/presets migrate on load', () {
      final migrated = DnsSettings.fromJson(<String, dynamic>{
        'remoteServer': '119.29.29.29',
        'directServer': '223.5.5.5',
      });
      expect(migrated.remoteServer, 'doh.pub');
      expect(migrated.directServer, 'dns.alidns.com');
      final empty = DnsSettings.fromJson(<String, dynamic>{});
      expect(empty.remoteServer, 'dns.google');
      expect(empty.directServer, 'dns.alidns.com');
    });

    test('compiler never emits a plain-DNS IP as https server', () {
      final profile = recommendedProfile().copyWith(
        dns: const DnsSettings(
          remoteServer: '119.29.29.29',
          directServer: '223.5.5.5',
        ),
      );
      final config = compileConfig(profile, <ProxyNode>[_node()]);
      expect(_dnsServer(config, 'dns-remote')['type'], 'https');
      expect(_dnsServer(config, 'dns-remote')['server'], 'doh.pub');
      expect(_dnsServer(config, 'dns-direct')['type'], 'https');
      expect(_dnsServer(config, 'dns-direct')['server'], 'dns.alidns.com');
      // Domain-addressed DoH servers must carry domain_resolver
      // (sing-box 1.15: "missing domain resolver for domain
      // server address" startup fatal otherwise).
      for (final tag in <String>['dns-remote', 'dns-direct']) {
        final resolver = _dnsServer(config, tag)['domain_resolver'] as Map?;
        expect(resolver?['server'], 'dns-local', reason: tag);
      }
    });

    test('IP-addressed DoH servers need no domain_resolver', () {
      final profile = recommendedProfile().copyWith(
        dns: const DnsSettings(
          remoteServer: '1.1.1.1',
          directServer: '8.8.8.8',
        ),
      );
      final config = compileConfig(profile, <ProxyNode>[_node()]);
      expect(_dnsServer(config, 'dns-remote').containsKey('domain_resolver'),
          isFalse);
      expect(_dnsServer(config, 'dns-direct').containsKey('domain_resolver'),
          isFalse);
    });
  });

  group('fallback filter switch', () {
    test('compiler gate: off drops evaluate + match_response only', () {
      final on = compileConfig(recommendedProfile(), <ProxyNode>[_node()]);
      expect(_dnsRules(on).any((r) => r['action'] == 'evaluate'), isTrue);
      expect(_dnsRules(on).any((r) => r['match_response'] == true), isTrue);

      final off = compileConfig(
        recommendedProfile(),
        <ProxyNode>[_node()],
        options: const CompileOptions(dnsFallbackFilter: false),
      );
      final rules = _dnsRules(off);
      expect(rules.any((r) => r['action'] == 'evaluate'), isFalse);
      expect(rules.any((r) => r['match_response'] == true), isFalse);
      // Known-CN direct resolution and FakeIP are untouched.
      expect(
        rules.any((r) =>
            r['server'] == 'dns-direct' &&
            (r['rule_set'] as List?)?.contains('geosite-cn') == true),
        isTrue,
      );
      expect(rules.any((r) => r['server'] == 'dns-fake'), isTrue);
    });

    test('respect-rules off also disables the fallback probe', () {
      final config = compileConfig(
        recommendedProfile(),
        <ProxyNode>[_node()],
        options: const CompileOptions(
          dnsRespectRules: false,
          dnsFallbackFilter: true,
        ),
      );
      expect(_dnsRules(config).any((r) => r['action'] == 'evaluate'), isFalse);
    });

    test('tri-state: auto is privacy off / daily on, explicit wins', () {
      final auto = AppSettings();
      expect(auto.dnsFallbackFilter, isNull);
      expect(auto.resolveDnsFallbackFilter('preset-privacy'), isFalse);
      expect(auto.resolveDnsFallbackFilter('preset-daily'), isTrue);
      expect(auto.resolveDnsFallbackFilter('preset-minimal'), isTrue);
      expect(auto.resolveDnsFallbackFilter('custom-1'), isTrue);

      final forcedOn = AppSettings(dnsFallbackFilter: true);
      expect(forcedOn.resolveDnsFallbackFilter('preset-privacy'), isTrue);
      final forcedOff = AppSettings(dnsFallbackFilter: false);
      expect(forcedOff.resolveDnsFallbackFilter('preset-daily'), isFalse);
    });

    test('tri-state persistence: auto absent, explicit round-trips', () {
      expect(AppSettings().toJson().containsKey('dnsFallbackFilter'), isFalse);
      expect(
          AppSettings.fromJson(<String, dynamic>{}).dnsFallbackFilter, isNull);
      for (final bool v in <bool>[true, false]) {
        final back =
            AppSettings.fromJson(AppSettings(dnsFallbackFilter: v).toJson());
        expect(back.dnsFallbackFilter, v);
      }
      // Garbage falls back to auto instead of crashing.
      expect(
        AppSettings.fromJson(<String, dynamic>{'dnsFallbackFilter': 'yes'})
            .dnsFallbackFilter,
        isNull,
      );
    });
  });

  group('effective strategy / ECS / FakeIP validation', () {
    test('IPv6 block forces ipv4_only on every emitted resolver', () {
      final profile = recommendedProfile().copyWith(
        dns: const DnsSettings(strategy: 'prefer_ipv6'),
      );
      final config = compileConfig(
        profile,
        <ProxyNode>[_node()],
        options: const CompileOptions(ipv6Mode: 'block'),
      );
      expect((config['dns'] as Map)['strategy'], 'ipv4_only');
      for (final tag in <String>['dns-remote', 'dns-direct']) {
        final resolver = _dnsServer(config, tag)['domain_resolver'] as Map;
        expect(resolver['strategy'], 'ipv4_only', reason: tag);
      }
      final direct =
          ((config['outbounds'] as List).cast<Map<String, dynamic>>())
              .firstWhere((Map<String, dynamic> o) => o['tag'] == 'direct');
      expect((direct['domain_resolver'] as Map)['strategy'], 'ipv4_only');
      expect(
        (((config['route'] as Map)['default_domain_resolver']
            as Map)['strategy']),
        'ipv4_only',
      );
    });

    test('unknown imported strategy falls back to prefer_ipv4', () {
      expect(
        DnsSettings.fromJson(<String, dynamic>{'strategy': 'bogus'}).strategy,
        'prefer_ipv4',
      );
      final profile = recommendedProfile().copyWith(
        dns: const DnsSettings(strategy: 'bogus'),
      );
      final config = compileConfig(profile, <ProxyNode>[_node()]);
      expect((config['dns'] as Map)['strategy'], 'prefer_ipv4');
    });

    test('malformed ECS is dropped, never emitted to the kernel', () {
      for (final ecs in <String>['999.1.1.1/24', '1.2.3.0/999', '1.2.3.0/x']) {
        final config = compileConfig(
          recommendedProfile(),
          <ProxyNode>[_node()],
          options: CompileOptions(dnsEcsSubnet: ecs),
        );
        expect((config['dns'] as Map).containsKey('client_subnet'), isFalse,
            reason: ecs);
      }
      final ok = compileConfig(
        recommendedProfile(),
        <ProxyNode>[_node()],
        options: const CompileOptions(dnsEcsSubnet: '203.0.113.0/24'),
      );
      expect((ok['dns'] as Map)['client_subnet'], '203.0.113.0/24');
    });

    test('FakeIP ranges must match their address family', () {
      final swapped = recommendedProfile().copyWith(
        dns: const DnsSettings(
          fakeIpInet4Range: 'fc00::/18',
          fakeIpInet6Range: '198.18.0.0/15',
        ),
      );
      final issues = validateCompileInputs(swapped, <ProxyNode>[_node()]);
      expect(
        issues.any((i) => i.code == 'dns_fakeip_range_invalid'),
        isTrue,
      );
      final fine =
          validateCompileInputs(recommendedProfile(), <ProxyNode>[_node()]);
      expect(
        fine.any((i) => i.code == 'dns_fakeip_range_invalid'),
        isFalse,
      );
    });
  });

  group('DNS next batch', () {
    test('private suffixes resolve locally first, always', () {
      for (final options in <CompileOptions>[
        const CompileOptions(),
        const CompileOptions(dnsRespectRules: false),
      ]) {
        final rules = _dnsRules(compileConfig(
            recommendedProfile(), <ProxyNode>[_node()],
            options: options));
        expect(rules.first['domain_suffix'],
            <String>['local', 'lan', 'home.arpa']);
        expect(rules.first['server'], 'dns-local');
      }
    });

    test('PTR: private reverse local, public refused before DoH rules',
        () {
      final rules = _dnsRules(
          compileConfig(recommendedProfile(), <ProxyNode>[_node()]));
      // Private reverse zones resolve locally, right after the
      // private-suffix rule.
      final reverse = rules[1];
      expect(reverse['server'], 'dns-local');
      final suffixes = (reverse['domain_suffix'] as List).cast<String>();
      expect(
          suffixes,
          containsAll(<String>[
            '10.in-addr.arpa',
            '16.172.in-addr.arpa',
            '31.172.in-addr.arpa',
            '168.192.in-addr.arpa',
            '254.169.in-addr.arpa',
            '127.in-addr.arpa',
            '8.e.f.ip6.arpa',
            'b.e.f.ip6.arpa',
          ]));
      // Not private: 172.32, FakeIP 198.18/15, ULA/FakeIP-v6
      // fc00::/7, CGNAT — none may reach the system resolver.
      for (final s in <String>[
        '32.172.in-addr.arpa',
        '18.198.in-addr.arpa',
        '19.198.in-addr.arpa',
        'c.f.ip6.arpa',
        'd.f.ip6.arpa',
        '64.100.in-addr.arpa',
      ]) {
        expect(suffixes, isNot(contains(s)), reason: s);
      }
      // Public PTR is refused before ads / respect-rules /
      // fallback / FakeIP can claim it, so it never rides the
      // exit pool to the foreign DoH (the per-address 400
      // flood) nor leaks to the domestic DoH.
      final ptrIdx = rules.indexWhere((r) =>
          r['action'] == 'reject' &&
          (r['query_type'] as List?)?.contains('PTR') == true);
      expect(ptrIdx, 2);
      expect(rules[ptrIdx]['no_drop'], isTrue);
      for (final server in <String>['dns-direct', 'dns-fake']) {
        final idx = rules.indexWhere((r) => r['server'] == server);
        if (idx >= 0) expect(ptrIdx, lessThan(idx), reason: server);
      }
      final evalIdx = rules.indexWhere((r) => r['action'] == 'evaluate');
      if (evalIdx >= 0) expect(ptrIdx, lessThan(evalIdx));

      // Independent of respect-rules and FakeIP: both off still
      // refuses PTR instead of falling through to dns-remote.
      final bare = _dnsRules(compileConfig(
        recommendedProfile().copyWith(
          dns: const DnsSettings(fakeIpEnabled: false),
        ),
        <ProxyNode>[_node()],
        options: const CompileOptions(
          dnsRespectRules: false,
          dnsFallbackFilter: false,
        ),
      ));
      expect(
          bare.any((r) =>
              r['action'] == 'reject' &&
              (r['query_type'] as List?)?.contains('PTR') == true),
          isTrue);

      // Direct-final mode keeps normal PTR resolution (no PTR
      // reject), while private reverse still resolves locally.
      final direct = _dnsRules(compileConfig(
        recommendedProfile().copyWith(finalDirect: true),
        <ProxyNode>[_node()],
      ));
      expect(
          direct.any((r) =>
              (r['query_type'] as List?)?.contains('PTR') == true),
          isFalse);
      expect(direct[1]['server'], 'dns-local');
    });

    test('fallback probe timeout capped at 2s, lower user timeout wins', () {
      Map<String, dynamic> evaluateOf(CompileOptions options) =>
          _dnsRules(compileConfig(recommendedProfile(), <ProxyNode>[_node()],
                  options: options))
              .firstWhere((r) => r['action'] == 'evaluate');
      expect(evaluateOf(const CompileOptions())['timeout'], '2s');
      expect(
          evaluateOf(
              const CompileOptions(dnsQueryTimeoutSeconds: 30))['timeout'],
          '2s');
      expect(
          evaluateOf(
              const CompileOptions(dnsQueryTimeoutSeconds: 1))['timeout'],
          '1s');
      final matchRoutes =
          _dnsRules(compileConfig(recommendedProfile(), <ProxyNode>[_node()]))
              .where((r) => r['match_response'] == true);
      expect(matchRoutes, isNotEmpty);
      for (final r in matchRoutes) {
        expect(r['timeout'], '2s');
      }
    });

    test('IPv6 block/direct never hand out FakeIP AAAA; tunnel does', () {
      Map<String, dynamic> fakeRule(String mode) =>
          _dnsRules(compileConfig(recommendedProfile(), <ProxyNode>[_node()],
                  options: CompileOptions(ipv6Mode: mode)))
              .firstWhere(
                  (r) => r['server'] == 'dns-fake' && r['rule_set'] == null);
      expect(fakeRule('tunnel')['query_type'], <String>['A', 'AAAA']);
      expect(fakeRule('direct')['query_type'], <String>['A']);
      expect(fakeRule('block')['query_type'], <String>['A']);

      final blockRules = _dnsRules(compileConfig(
          recommendedProfile(), <ProxyNode>[_node()],
          options: const CompileOptions(ipv6Mode: 'block')));
      // Explicit AAAA refusal (no rule_set), after private suffix.
      final rejectIdx = blockRules.indexWhere((r) =>
          r['action'] == 'reject' &&
          (r['query_type'] as List?)?.contains('AAAA') == true &&
          r['rule_set'] == null);
      expect(rejectIdx, greaterThan(0));
      expect(
          blockRules.any((r) =>
              r['server'] == 'dns-fake' &&
              (r['query_type'] as List).contains('AAAA')),
          isFalse);

      // Direct + prefer_ipv4: CN AAAA refused (fall back to A),
      // not FakeIP.
      final directRules = _dnsRules(compileConfig(
          recommendedProfile(), <ProxyNode>[_node()],
          options: const CompileOptions(ipv6Mode: 'direct')));
      expect(
          directRules.any((r) =>
              r['action'] == 'reject' &&
              (r['rule_set'] as List?)?.contains('geosite-cn') == true),
          isTrue);
      expect(
          directRules.any((r) =>
              r['server'] == 'dns-fake' &&
              (r['query_type'] as List).contains('AAAA')),
          isFalse);
    });

    test('node-domain direct-DoH switch persists and compiles', () {
      expect(AppSettings().nodeDomainResolverDirectDoh, isFalse);
      final back = AppSettings.fromJson(
          AppSettings(nodeDomainResolverDirectDoh: true).toJson());
      expect(back.nodeDomainResolverDirectDoh, isTrue);
      expect(
          AppSettings.fromJson(<String, dynamic>{}).nodeDomainResolverDirectDoh,
          isFalse);

      String resolverOf(CompileOptions options) =>
          ((compileConfig(recommendedProfile(), <ProxyNode>[_node()],
                  options: options)['route'] as Map)['default_domain_resolver']
              as Map)['server'] as String;
      expect(resolverOf(const CompileOptions()), 'dns-local');
      expect(
          resolverOf(const CompileOptions(nodeDomainResolverDirectDoh: true)),
          'dns-direct');
    });
  });

  testWidgets('single DNS drawer: sections, advanced fold, fallback pick',
      (tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              DnsSettingsDrawer(engine: engine, controller: controller),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    // 服务器 / 策略 / FakeIP / 回退过滤 / 泄漏 / 高级折叠 in one place.
    expect(find.text('境外主 DNS'), findsOneWidget);
    expect(find.text('解析策略'), findsWidgets);
    expect(find.text('FakeIP'), findsOneWidget);
    expect(find.text('遵循路由规则'), findsOneWidget);
    expect(find.text('回退过滤'), findsOneWidget);
    expect(find.textContaining('回退过滤取舍'), findsOneWidget);
    expect(find.text('DNS 泄漏防护'), findsOneWidget);
    expect(find.text('DNS 高级选项'), findsOneWidget);
    // Advanced rows stay folded until tapped.
    expect(find.text('DNS 反向映射'), findsNothing);
    await tester.tap(find.text('DNS 高级选项'));
    await tester.pump();
    expect(find.text('DNS 反向映射'), findsOneWidget);
    expect(find.text('ECS 子网（client_subnet）'), findsOneWidget);
    expect(find.textContaining('可能暴露大致位置'), findsOneWidget);
    expect(find.text('节点域名用国内 DoH 解析'), findsOneWidget);
    expect(find.textContaining('探测最多等 2 秒'), findsOneWidget);
    expect(find.textContaining('切换内置场景时保留不覆盖'), findsOneWidget);

    // Fallback tri-state picker writes the explicit choice.
    expect(controller.settings.dnsFallbackFilter, isNull);
    await tester.tap(find.text('自动'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭').last);
    await tester.pumpAndSettle();
    expect(controller.settings.dnsFallbackFilter, isFalse);
  });
}
