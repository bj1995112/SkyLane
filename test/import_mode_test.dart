/// Import-mode tests: subscriptions carrying policy groups / rules,
/// the nodes-only vs nodes+policies choice, and mapping warnings.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/ruleset_updater.dart';

const String clashWithPolicies = '''
proxies:
  - name: HK 01
    type: ss
    server: hk.example.com
    port: 8388
    cipher: aes-256-gcm
    password: secret
  - name: JP 01
    type: trojan
    server: jp.example.com
    port: 443
    password: secret
proxy-groups:
  - name: Proxy
    type: url-test
    proxies: [HK 01, JP 01]
  - name: Streaming
    type: select
    proxies: [Proxy, HK 01]
  - name: Fallback Group
    type: fallback
    proxies: [HK 01, JP 01]
rule-providers:
  ads:
    type: http
    behavior: domain
    url: https://example.com/ads.yaml
    path: ./ads.yaml
rules:
  - DOMAIN-SUFFIX,openai.com,Proxy
  - DOMAIN-KEYWORD,youtube,Streaming
  - IP-CIDR,91.108.4.0/22,Proxy,no-resolve
  - GEOIP,CN,DIRECT
  - GEOSITE,category-ads-all,REJECT
  - RULE-SET,ads,REJECT
  - USER-AGENT,Telegram*,Proxy
  - MATCH,Proxy
''';

void main() {
  group('routing info detection', () {
    test('clash yaml with groups/rules reports hasRoutingInfo', () {
      final result = parseSubscription(clashWithPolicies);
      expect(result.nodes, hasLength(2));
      expect(result.hasRoutingInfo, isTrue);
      expect(result.routingSummary.groups, hasLength(3));
      expect(result.routingSummary.groups.first.name, 'Proxy');
      expect(result.routingSummary.groups.first.type, 'url-test');
      expect(result.routingSummary.groups.first.memberCount, 2);
      expect(result.routingSummary.ruleCount, 8);
      expect(result.routingSummary.ruleProviderCount, 1);
    });

    test('plain link list has no routing info', () {
      final result = parseSubscription(
        'trojan://pw@a.example.com:443#A\n',
      );
      expect(result.hasRoutingInfo, isFalse);
    });

    test('sing-box json with route reports hasRoutingInfo', () {
      final result = parseSubscription('''
{
  "outbounds": [
    {"type": "selector", "tag": "Proxy", "outbounds": ["HK 01"]},
    {"type": "trojan", "tag": "HK 01", "server": "hk.example.com",
     "server_port": 443, "password": "pw",
     "tls": {"enabled": true, "server_name": "hk.example.com"}},
    {"type": "direct", "tag": "direct"}
  ],
  "route": {
    "rules": [
      {"domain_suffix": ["openai.com"], "outbound": "Proxy"},
      {"rule_set": ["geosite-cn"], "outbound": "direct"}
    ],
    "rule_set": [
      {"type": "remote", "tag": "geosite-cn", "format": "binary",
       "url": "https://example.com/geosite-cn.srs"}
    ],
    "final": "Proxy"
  },
  "dns": {"servers": []}
}
''');
      expect(result.nodes, hasLength(1));
      expect(result.hasRoutingInfo, isTrue);
      expect(result.routingSummary.groups.single.name, 'Proxy');
      expect(result.routingSummary.ruleCount, 2);
      expect(result.routingSummary.hasDns, isTrue);
    });
  });

  group('import modes', () {
    test('nodesOnly keeps preset profile', () {
      final result = parseSubscription(clashWithPolicies);
      final outcome = applyImportMode(result, ImportMode.nodesOnly);
      expect(outcome.mode, ImportMode.nodesOnly);
      expect(outcome.profile.id, 'preset-minimal');
      expect(outcome.warnings, isEmpty);
      expect(outcome.nodes, hasLength(2));
    });

    test('nodesAndPolicies maps groups and rules', () {
      final result = parseSubscription(clashWithPolicies);
      final outcome = applyImportMode(result, ImportMode.nodesAndPolicies);
      expect(outcome.mode, ImportMode.nodesAndPolicies);

      final profile = outcome.profile;
      // Pools: Proxy / Streaming / Fallback Group.
      expect(profile.pools.map((p) => p.name),
          containsAll(<String>['Proxy', 'Streaming', 'Fallback Group']));
      // Nested group member expanded to nodes.
      final streaming = profile.pools.firstWhere((p) => p.name == 'Streaming');
      expect(streaming.nodeIds, hasLength(2));

      // Selector mapping: url-test policy is auto, select is manual,
      // fallback is failover (checked via the policies bound to them).
      final byTarget = <String, FlowPolicy>{
        for (final p in profile.policies) p.flowClass.name: p,
      };
      expect(
        byTarget['DOMAIN-SUFFIX,openai.com,Proxy']?.selectorType,
        SelectorType.auto,
      );
      expect(
        byTarget['DOMAIN-KEYWORD,youtube,Streaming']?.selectorType,
        SelectorType.manual,
      );

      // GEOIP,CN -> geoip-cn rule-set + direct; GEOSITE ads -> reject.
      final geoipPolicy = byTarget['GEOIP,CN,DIRECT']!;
      expect(geoipPolicy.action.type, FlowActionType.direct);
      expect(geoipPolicy.flowClass.ruleSetTags, ['geoip-cn']);
      expect(
        profile.ruleSets.map((r) => r.tag),
        containsAll(<String>['geoip-cn', 'geosite-category-ads-all']),
      );
      // GEOSITE ads + RULE-SET ads are consecutive REJECT rules and
      // aggregate into one policy carrying both rule-set tags.
      final rejectPolicies = profile.policies
          .where((p) => p.action.type == FlowActionType.reject)
          .toList();
      expect(rejectPolicies, hasLength(1));
      expect(
        rejectPolicies.single.flowClass.ruleSetTags,
        containsAll(<String>['geosite-category-ads-all', 'provider-ads']),
      );

      // MATCH,Proxy becomes route.final.
      expect(profile.finalDirect, isFalse);
      expect(profile.finalPoolId, isNotNull);

      // Mapped profile compiles.
      final config = compileConfig(profile, outcome.nodes);
      expect((config['route'] as Map)['final'], 'Proxy');
    });

    test('unmappable rules become warnings, not silent drops', () {
      final result = parseSubscription(clashWithPolicies);
      final outcome = applyImportMode(result, ImportMode.nodesAndPolicies);
      // YAML rule-providers now map to downloadable rule sets.
      // USER-AGENT is unmappable, and the IP-CIDR no-resolve
      // option has no faithful sing-box equivalent, so both
      // are reported instead of silently dropped/approximated.
      expect(outcome.warnings.length, 2);
      expect(outcome.warnings.join('\n'), contains('USER-AGENT'));
      expect(outcome.warnings.join('\n'), contains('no-resolve'));
    });

    test('subscription remembers last import mode', () {
      final sub = Subscription(
        id: 's1',
        name: 'Airport',
        url: 'https://example.com/sub',
        lastImportMode: ImportMode.nodesAndPolicies,
      );
      final restored = Subscription.fromJson(sub.toJson());
      expect(restored.lastImportMode, ImportMode.nodesAndPolicies);
      // Old files without the field default to nodesOnly.
      final legacy = Subscription.fromJson(<String, dynamic>{
        'id': 's2',
        'name': 'Old',
        'url': 'https://example.com/old',
      });
      expect(legacy.lastImportMode, ImportMode.nodesOnly);
    });
  });

  group('ruleset updater skeleton', () {
    test('verify accepts valid SRS, rejects garbage', () async {
      final updater = LocalRulesetUpdater(directoryPath: '/tmp/skylane-test');
      const ref = RuleSetRef(
        tag: 'geosite-cn',
        url: 'https://example.com/geosite-cn.srs',
      );
      expect(
        await updater.verify(ref, <int>[
          83,
          82,
          83,
          1,
          120,
          156,
          99,
          100,
          248,
          207,
          0,
          0,
          2,
          6,
          1,
          1
        ]),
        isTrue,
      );
      expect(await updater.verify(ref, <int>[1, 2, 3]), isFalse);
      expect(await updater.verify(ref, const <int>[]), isFalse);
    });

    test('rule-set ref version/updatedAt round-trip', () {
      final ref = RuleSetRef(
        tag: 'geosite-cn',
        url: 'https://example.com/geosite-cn.srs',
        version: '2026-12-28',
        updatedAt: DateTime.utc(2026, 12, 28),
      );
      final restored = RuleSetRef.fromJson(ref.toJson());
      expect(restored.version, '2026-12-28');
      expect(restored.updatedAt, DateTime.utc(2026, 12, 28));
    });
  });
}
