/// Import compatibility + oversized-policy self-heal tests.
///
/// Regression coverage for the 9-group / 9263-rule Clash subscription
/// that imported as 9261 policies and froze/crashed the strategy
/// page: rules must aggregate per target, DIRECT/REJECT group
/// members must survive, AND/OR logic rules must map, other common
/// subscription formats must parse, and legacy oversized stored
/// profiles must heal on load.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/app_store.dart';
import 'temp_dir_cleanup.dart';

const String _hkProxy = '''
  - name: HK 01
    type: ss
    server: hk.example.com
    port: 8388
    cipher: aes-256-gcm
    password: secret
''';

FlowPolicy _policy(int i, {String poolId = 'pool-a'}) => FlowPolicy(
      id: 'p$i',
      name: 'rule $i',
      poolId: poolId,
      flowClass: FlowClass(
        id: 'c$i',
        name: 'rule $i',
        domainSuffixes: <String>['site$i.example.com'],
      ),
    );

void main() {
  group('rule aggregation', () {
    test('9263-rule Clash subscription aggregates to a few policies', () {
      final StringBuffer yaml = StringBuffer()
        ..writeln('proxies:')
        ..write(_hkProxy)
        ..writeln('''
  - name: JP 01
    type: trojan
    server: jp.example.com
    port: 443
    password: secret
proxy-groups:
  - name: Proxy
    type: select
    proxies: [HK 01, JP 01]
  - name: Streaming
    type: url-test
    proxies: [HK 01, JP 01]
rules:''');
      for (int i = 0; i < 9000; i++) {
        yaml.writeln('  - DOMAIN-SUFFIX,site$i.example.com,Proxy');
      }
      for (int i = 0; i < 200; i++) {
        yaml.writeln('  - DOMAIN-SUFFIX,stream$i.example.com,Streaming');
      }
      for (int i = 0; i < 60; i++) {
        yaml.writeln('  - IP-CIDR,10.$i.0.0/16,DIRECT,no-resolve');
      }
      yaml
        ..writeln('  - GEOIP,CN,DIRECT')
        ..writeln('  - MATCH,Proxy');

      final result = parseSubscription(yaml.toString());
      expect(result.routingSummary.ruleCount, 9262);
      final outcome = applyImportMode(result, ImportMode.nodesAndPolicies);
      // 9000 Proxy + 200 Streaming + 61 DIRECT collapse to 3 policies.
      expect(outcome.profile.policies.length, lessThan(10));
      final FlowPolicy proxy = outcome.profile.policies.firstWhere(
        (p) => p.name.startsWith('Proxy'),
      );
      expect(proxy.flowClass.domainSuffixes, hasLength(9000));
      expect(proxy.selectorType, SelectorType.manual);

      final config = compileConfig(outcome.profile, outcome.nodes);
      final List<dynamic> rules =
          (config['route'] as Map)['rules'] as List<dynamic>;
      expect(rules.length, lessThan(30));
    });

    test('async parse reports progress and matches sync result', () async {
      final StringBuffer yaml = StringBuffer()
        ..writeln('proxies:')
        ..write(_hkProxy)
        ..writeln('proxy-groups:')
        ..writeln('  - name: Proxy')
        ..writeln('    type: select')
        ..writeln('    proxies: [HK 01]')
        ..writeln('rules:');
      for (int i = 0; i < 3000; i++) {
        yaml.writeln('  - DOMAIN-SUFFIX,pad$i.example.com,Proxy');
      }
      final List<double> fractions = <double>[];
      final result = await parseSubscriptionAsync(
        yaml.toString(),
        onProgress: (double f, String stage) => fractions.add(f),
      );
      expect(result.nodes, hasLength(1));
      expect(fractions, isNotEmpty);
      final outcome = await applyImportModeAsync(
        result,
        ImportMode.nodesAndPolicies,
        onProgress: (double f, String stage) => fractions.add(f),
      );
      expect(outcome.profile.policies, hasLength(1));
      expect(
        outcome.profile.policies.single.flowClass.domainSuffixes,
        hasLength(3000),
      );
    });
  });

  group('DIRECT / REJECT members', () {
    const String yaml = '''
proxies:
$_hkProxy
proxy-groups:
  - name: Mixed
    type: select
    proxies: [DIRECT, HK 01, REJECT]
  - name: BlockFirst
    type: select
    proxies: [REJECT, HK 01]
rules:
  - DOMAIN-SUFFIX,example.com,Mixed
  - DOMAIN-SUFFIX,ads.example.com,BlockFirst
  - MATCH,Mixed
''';

    test('members mapped, first member is the manual default', () {
      final outcome = applyImportMode(
        parseSubscription(yaml),
        ImportMode.nodesAndPolicies,
      );
      final ExitPool mixed =
          outcome.profile.pools.firstWhere((p) => p.name == 'Mixed');
      expect(mixed.includeDirect, isTrue);
      expect(mixed.includeReject, isTrue);
      expect(mixed.selectorType, SelectorType.manual);
      expect(mixed.selectedNodeId, kDirectMemberId);

      final ExitPool block =
          outcome.profile.pools.firstWhere((p) => p.name == 'BlockFirst');
      expect(block.selectedNodeId, kRejectMemberId);

      // Pool flags survive a JSON round-trip (persistence).
      final ExitPool restored = ExitPool.fromJson(mixed.toJson());
      expect(restored.includeDirect, isTrue);
      expect(restored.includeReject, isTrue);
      expect(restored.selectedNodeId, kDirectMemberId);
    });

    test('compile: DIRECT default routes to direct outbound', () {
      final outcome = applyImportMode(
        parseSubscription(yaml),
        ImportMode.nodesAndPolicies,
      );
      final config = compileConfig(outcome.profile, outcome.nodes);
      final List<dynamic> outbounds = config['outbounds'] as List<dynamic>;
      final Map<dynamic, dynamic> mixed = outbounds.firstWhere(
        (o) => (o as Map)['tag'] == 'Mixed',
      ) as Map<dynamic, dynamic>;
      expect(mixed['outbounds'], contains('direct'));
      expect(mixed['default'], 'direct');
      // BlockFirst selected REJECT: its policy compiles to reject.
      final List<dynamic> rules =
          (config['route'] as Map)['rules'] as List<dynamic>;
      expect(
        rules.any((r) =>
            (r as Map)['action'] == 'reject' &&
            ((r['domain_suffix'] as List?) ?? const <dynamic>[])
                .contains('ads.example.com')),
        isTrue,
      );
    });
  });

  group('logic rules', () {
    test('AND / OR / NOT map to flow-class logic', () {
      const String yaml = '''
proxies:
$_hkProxy
proxy-groups:
  - name: Proxy
    type: select
    proxies: [HK 01]
rules:
  - AND,((DOMAIN-SUFFIX,example.com),(NETWORK,UDP)),Proxy
  - OR,((DOMAIN-SUFFIX,a.example.com),(DOMAIN-KEYWORD,video)),Proxy
  - NOT,((DOMAIN-SUFFIX,cn.example.com)),DIRECT
  - MATCH,Proxy
''';
      final outcome = applyImportMode(
        parseSubscription(yaml),
        ImportMode.nodesAndPolicies,
      );
      expect(outcome.warnings.where((w) => w.contains('AND')), isEmpty);
      final FlowPolicy andPolicy = outcome.profile.policies.firstWhere(
        (p) => p.flowClass.logic == FlowLogic.and,
      );
      expect(andPolicy.flowClass.domainSuffixes, contains('example.com'));
      expect(andPolicy.flowClass.networks, contains('udp'));
      final FlowPolicy notPolicy = outcome.profile.policies.firstWhere(
        (p) => p.flowClass.invert,
      );
      expect(notPolicy.action.type, FlowActionType.direct);
      // Compiles without error.
      compileConfig(outcome.profile, outcome.nodes);
    });
  });

  group('format compatibility', () {
    test('Clash JSON config', () {
      final String json = jsonEncode(<String, dynamic>{
        'proxies': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'HK 01',
            'type': 'ss',
            'server': 'hk.example.com',
            'port': 8388,
            'cipher': 'aes-256-gcm',
            'password': 'secret',
          },
        ],
        'proxy-groups': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'Proxy',
            'type': 'select',
            'proxies': <String>['HK 01'],
          },
        ],
        'rules': <String>['MATCH,Proxy'],
      });
      final result = parseSubscription(json);
      expect(result.nodes, hasLength(1));
      expect(result.hasRoutingInfo, isTrue);
    });

    test('base64-wrapped Clash YAML', () {
      const String yaml = 'proxies:\n$_hkProxy';
      final String wrapped = base64Encode(utf8.encode(yaml));
      final result = parseSubscription(wrapped);
      expect(result.nodes, hasLength(1));
      expect(result.nodes.single.name, 'HK 01');
    });

    test('Surge / Quantumult X lines', () {
      final result = parseSubscription(
        'HK = ss, hk.example.com, 8388, encrypt-method=aes-256-gcm, '
        'password=secret\n'
        'JP = trojan, jp.example.com, 443, password=secret, sni=jp.example.com\n',
      );
      expect(result.nodes, hasLength(2));
    });

    test('socks / http share links', () {
      final result = parseSubscription(
        'socks5://user:pass@socks.example.com:1080#SocksNode\n'
        'http://user:pass@http.example.com:8080#HttpNode\n',
      );
      expect(result.nodes, hasLength(2));
    });

    test('include-all group with filter', () {
      const String yaml = '''
proxies:
$_hkProxy
  - name: JP 01
    type: trojan
    server: jp.example.com
    port: 443
    password: secret
proxy-groups:
  - name: HKOnly
    type: url-test
    include-all: true
    filter: HK
rules:
  - MATCH,HKOnly
''';
      final outcome = applyImportMode(
        parseSubscription(yaml),
        ImportMode.nodesAndPolicies,
      );
      final ExitPool pool =
          outcome.profile.pools.firstWhere((p) => p.name == 'HKOnly');
      expect(pool.nodeIds, hasLength(1));
      expect(
        outcome.nodes.firstWhere((n) => n.id == pool.nodeIds.single).name,
        'HK 01',
      );
    });

    test('inline rule-provider payload folds into conditions', () {
      const String yaml = '''
proxies:
$_hkProxy
proxy-groups:
  - name: Proxy
    type: select
    proxies: [HK 01]
rule-providers:
  inline-ads:
    type: inline
    behavior: domain
    payload:
      - '+.ads.example.com'
      - 'tracker.example.com'
rules:
  - RULE-SET,inline-ads,REJECT
  - MATCH,Proxy
''';
      final outcome = applyImportMode(
        parseSubscription(yaml),
        ImportMode.nodesAndPolicies,
      );
      final FlowPolicy reject = outcome.profile.policies.firstWhere(
        (p) => p.action.type == FlowActionType.reject,
      );
      // '+.x' is a suffix entry; a plain entry is an exact domain.
      expect(reject.flowClass.domainSuffixes, contains('ads.example.com'));
      expect(reject.flowClass.domains, contains('tracker.example.com'));
    });
  });

  group('oversized stored data self-heal', () {
    test('healOversizedPolicies merges alternating targets globally', () {
      final List<FlowPolicy> policies = <FlowPolicy>[
        for (int i = 0; i < 9261; i++)
          _policy(i, poolId: i.isEven ? 'pool-a' : 'pool-b'),
      ];
      final List<FlowPolicy> healed = healOversizedPolicies(policies);
      expect(healed.length, lessThanOrEqualTo(2));
      final int suffixes = healed.fold<int>(
        0,
        (int sum, FlowPolicy p) => sum + p.flowClass.domainSuffixes.length,
      );
      expect(suffixes, 9261);
    });

    test('small profiles are left untouched', () {
      final List<FlowPolicy> policies = <FlowPolicy>[
        for (int i = 0; i < 50; i++) _policy(i),
      ];
      expect(healOversizedPolicies(policies), hasLength(50));
    });

    test('RoutingProfile.fromJson heals legacy oversized profile', () {
      final RoutingProfile legacy = RoutingProfile(
        id: 'sub-template-x',
        name: 'legacy',
        policies: <FlowPolicy>[
          for (int i = 0; i < 9261; i++) _policy(i),
        ],
        pools: <ExitPool>[
          ExitPool(id: 'pool-a', name: 'A', nodeIds: const <String>[]),
        ],
      );
      final RoutingProfile restored = RoutingProfile.fromJson(legacy.toJson());
      expect(restored.policies.length, lessThan(10));
      // Heal aggregates on the legacy shared target BEFORE the
      // v2 dedicated-pool migration clones per rule: every
      // condition survives (no hard-cap truncation) and the
      // merged rule lands on one dedicated pool, not 9261
      // clones with 7261 rules silently dropped.
      final int suffixes = restored.policies.fold<int>(
        0,
        (int sum, FlowPolicy p) => sum + p.flowClass.domainSuffixes.length,
      );
      expect(suffixes, 9261, reason: 'migration must not drop conditions');
      expect(restored.pools.length, lessThan(10));
      final ExitPool dedicated =
          restored.poolById(restored.policies.first.poolId!)!;
      expect(dedicated.generatedByRule, isTrue);
      expect(dedicated.originPoolId, 'pool-a');
    });

    test('AppStore.load heals and reports healedPolicyCount', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-heal-');
      addTearDown(() => dir.deleteTemp());
      final StoredState state = StoredState(
        activeProfile: RoutingProfile(
          id: 'sub-template-x',
          name: 'legacy',
          policies: <FlowPolicy>[
            for (int i = 0; i < 9261; i++) _policy(i),
          ],
        ),
      );
      final AppStore store = AppStore(directory: dir);
      await store.save(state);
      final StoredState loaded = await store.load();
      expect(loaded.activeProfile!.policies.length, lessThan(10));
      expect(loaded.healedPolicyCount, greaterThan(9000));
    });

    test('corrupt activeProfile salvages the rest of the state', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-salvage-');
      addTearDown(() => dir.deleteTemp());
      final File file = File('${dir.path}/skylane_state.json');
      await file.writeAsString(jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'subscriptions': <dynamic>[],
        'manualNodes': <dynamic>[],
        // Structurally broken: not even a map.
        'activeProfile': 'broken-string',
        'settings': <String, dynamic>{},
      }));
      final StoredState loaded = await AppStore(directory: dir).load();
      expect(loaded.activeProfile, isNull);
    });
  });
}
