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
      expect(kDirectDohPresets.map(((String, String) p) => p.$1),
          containsAll(<String>['dns.alidns.com', 'doh.pub']));
    });

    test('foreign presets contain no domestic provider', () {
      final hosts = kRemoteDohPresets.map(((String, String) p) => p.$1);
      expect(hosts, isNot(contains('dns.alidns.com')));
      expect(hosts, isNot(contains('doh.pub')));
    });

    test('plain-DNS IPs normalize to the provider DoH host', () {
      expect(normalizeDohServerHost('223.5.5.5'), 'dns.alidns.com');
      expect(normalizeDohServerHost('223.6.6.6'), 'dns.alidns.com');
      expect(normalizeDohServerHost('119.29.29.29'), 'doh.pub');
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
        final resolver =
            _dnsServer(config, tag)['domain_resolver'] as Map?;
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
      expect(_dnsServer(config, 'dns-remote')
          .containsKey('domain_resolver'), isFalse);
      expect(_dnsServer(config, 'dns-direct')
          .containsKey('domain_resolver'), isFalse);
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

    // Fallback tri-state picker writes the explicit choice.
    expect(controller.settings.dnsFallbackFilter, isNull);
    await tester.tap(find.text('自动'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭').last);
    await tester.pumpAndSettle();
    expect(controller.settings.dnsFallbackFilter, isFalse);
  });
}
