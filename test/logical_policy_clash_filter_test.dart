/// P0-3 / P0-4 regressions.
///
/// P0-3: AND / inverted policies used to compile to one flat
/// sing-box default rule, whose address fields the kernel ORs
/// together — an AND policy was silently widened to OR and an
/// inverted policy inverted the kernel grouping instead of the
/// class logic. They now compile to `logical` rules, and the
/// match simulator evaluates both logical rules and the kernel
/// default-rule grouping faithfully.
///
/// P0-4: Clash `filter: (?i)…` threw in Dart and the group
/// silently became the whole pool (fail-open). RE2/regexp2 flag
/// constructs are now translated, and an uncompilable filter
/// fails closed (adds no nodes).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/match_simulator.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/ruleset_match.dart';

ProxyNode _node(String id) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: 'example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
    );

/// One direct policy under test; everything else falls to the
/// proxy pool as route.final, so a hit reads `direct` and a miss
/// reads the pool tag.
RoutingProfile _profile(FlowClass flowClass) => RoutingProfile(
      id: 'p',
      name: 'p',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-1',
          name: '代理池',
          nodeIds: const <String>['n1'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'n1',
        ),
      ],
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'policy-test',
          name: '测试策略',
          flowClass: flowClass,
          action: const FlowAction.direct(),
        ),
      ],
      finalPoolId: 'pool-1',
    );

List<Map<String, dynamic>> _routeRules(RoutingProfile profile) {
  final Map<String, dynamic> config =
      compileConfig(profile, <ProxyNode>[_node('n1')]);
  return ((config['route'] as Map<String, dynamic>)['rules'] as List<dynamic>)
      .whereType<Map<String, dynamic>>()
      .toList();
}

Future<SimOutcome> _sim(FlowClass flowClass, String domain, {int port = 443}) {
  final RoutingProfile profile = _profile(flowClass);
  final Map<String, dynamic> config =
      compileConfig(profile, <ProxyNode>[_node('n1')]);
  return simulateCompiledConfig(
    config,
    profile,
    SimInput(
      domain: domain,
      port: port,
      resolvedIps: const <String>['8.8.8.8'],
    ),
  );
}

void main() {
  group('P0-3 AND / invert policies compile to logical rules', () {
    test('AND suffix+keyword nests logical and, simulator agrees', () async {
      final FlowClass c = FlowClass(
        id: 'c',
        name: 'c',
        domainSuffixes: const <String>['example.com'],
        domainKeywords: const <String>['video'],
        logic: FlowLogic.and,
      );
      final Map<String, dynamic> rule = _routeRules(_profile(c))
          .singleWhere((Map<String, dynamic> r) => r['type'] == 'logical');
      expect(rule['mode'], 'and');
      expect(rule.containsKey('invert'), isFalse);
      expect(
        rule['rules'],
        <Map<String, dynamic>>[
          <String, dynamic>{
            'domain_suffix': <String>['example.com'],
          },
          <String, dynamic>{
            'domain_keyword': <String>['video'],
          },
        ],
      );
      // Suffix only: the old flat rule hit here (kernel OR).
      expect((await _sim(c, 'www.example.com')).outboundTag, '代理池');
      // Keyword only.
      expect((await _sim(c, 'video.other.org')).outboundTag, '代理池');
      // Both.
      expect((await _sim(c, 'video.example.com')).outboundTag, 'direct');
    });

    test('AND suffix+port nests logical and', () async {
      final FlowClass c = FlowClass(
        id: 'c',
        name: 'c',
        domainSuffixes: const <String>['163.com'],
        ports: const <int>[993],
        logic: FlowLogic.and,
      );
      final Map<String, dynamic> rule = _routeRules(_profile(c))
          .singleWhere((Map<String, dynamic> r) => r['type'] == 'logical');
      expect(rule['mode'], 'and');
      expect((await _sim(c, 'imap.163.com', port: 443)).outboundTag, '代理池');
      final SimOutcome hit = await _sim(c, 'imap.163.com', port: 993);
      expect(hit.outboundTag, 'direct');
      expect(hit.hit!.detail, contains('993'));
    });

    test('inverted OR is NOT(A or B), not NOT(kernel grouping)', () async {
      final FlowClass c = FlowClass(
        id: 'c',
        name: 'c',
        domainSuffixes: const <String>['example.com'],
        ports: const <int>[993],
        invert: true,
      );
      final Map<String, dynamic> rule = _routeRules(_profile(c))
          .singleWhere((Map<String, dynamic> r) => r['type'] == 'logical');
      expect(rule['mode'], 'or');
      expect(rule['invert'], isTrue);
      // Suffix hits, port misses: NOT(A or B) is false. The old
      // flat rule inverted (suffix && port) and hit here.
      expect((await _sim(c, 'www.example.com')).outboundTag, '代理池');
      // Port hits alone.
      expect((await _sim(c, 'www.other.org', port: 993)).outboundTag, '代理池');
      // Neither: inverted hit.
      final SimOutcome hit = await _sim(c, 'www.other.org');
      expect(hit.outboundTag, 'direct');
      expect(hit.hit!.detail, contains('取反'));
    });

    test('inverted AND is NOT(A and B)', () async {
      final FlowClass c = FlowClass(
        id: 'c',
        name: 'c',
        domainSuffixes: const <String>['example.com'],
        domainKeywords: const <String>['video'],
        logic: FlowLogic.and,
        invert: true,
      );
      final Map<String, dynamic> rule = _routeRules(_profile(c))
          .singleWhere((Map<String, dynamic> r) => r['type'] == 'logical');
      expect(rule['mode'], 'and');
      expect(rule['invert'], isTrue);
      // Only one side hits: NOT(A and B) hits. The old flat rule
      // inverted (suffix or keyword) and missed here.
      expect((await _sim(c, 'www.example.com')).outboundTag, 'direct');
      expect((await _sim(c, 'video.example.com')).outboundTag, '代理池');
    });

    test('OR non-inverted stays one flat rule per group', () {
      final FlowClass c = FlowClass(
        id: 'c',
        name: 'c',
        domainSuffixes: const <String>['example.com'],
        domainKeywords: const <String>['video'],
      );
      final List<Map<String, dynamic>> rules = _routeRules(_profile(c));
      expect(rules.where((r) => r['type'] == 'logical'), isEmpty);
      expect(
        rules.where((r) => r.containsKey('domain_suffix')),
        hasLength(1),
      );
      expect(
        rules.where((r) => r.containsKey('domain_keyword')),
        hasLength(1),
      );
    });

    test('single-group invert stays a flat inverted rule', () async {
      final FlowClass c = FlowClass(
        id: 'c',
        name: 'c',
        domainSuffixes: const <String>['example.com'],
        invert: true,
      );
      final List<Map<String, dynamic>> rules = _routeRules(_profile(c));
      expect(rules.where((r) => r['type'] == 'logical'), isEmpty);
      expect(
        rules.singleWhere((r) => r.containsKey('domain_suffix'))['invert'],
        isTrue,
      );
      expect((await _sim(c, 'www.example.com')).outboundTag, '代理池');
      expect((await _sim(c, 'www.other.org')).outboundTag, 'direct');
    });

    test('evaluateFlowClassDomain AND needs every explicit field', () async {
      final RoutingProfile profile = _profile(FlowClass(id: 'x', name: 'x'));
      final FlowClass c = FlowClass(
        id: 'c',
        name: 'c',
        domainSuffixes: const <String>['example.com'],
        domainKeywords: const <String>['video'],
        logic: FlowLogic.and,
      );
      expect(
        (await evaluateFlowClassDomain(c, profile, 'www.example.com')).verdict,
        RulesetVerdict.miss,
      );
      expect(
        (await evaluateFlowClassDomain(c, profile, 'video.example.com'))
            .verdict,
        RulesetVerdict.hit,
      );
    });
  });

  group('P0-3 simulator kernel default-rule grouping', () {
    Future<SimOutcome> simRules(
      List<Map<String, dynamic>> rules,
      SimInput input,
    ) {
      final RoutingProfile profile = _profile(FlowClass(id: 'x', name: 'x'));
      return simulateCompiledConfig(
        <String, dynamic>{
          'route': <String, dynamic>{
            'rules': rules,
            'final': '代理池',
          },
        },
        profile,
        input,
      );
    }

    test('address fields OR, port bucket OR, buckets AND', () async {
      final List<Map<String, dynamic>> rules = <Map<String, dynamic>>[
        <String, dynamic>{
          'domain_suffix': <String>['example.com'],
          'domain_keyword': <String>['video'],
          'port': <int>[443],
          'port_range': <String>['8000:9000'],
          'action': 'route',
          'outbound': 'direct',
        },
      ];
      // Suffix hit + keyword miss + port_range hit: kernel hit.
      expect(
        (await simRules(
          rules,
          const SimInput(domain: 'www.example.com', port: 8443),
        ))
            .outboundTag,
        'direct',
      );
      // Address hit but neither port nor port_range: miss.
      expect(
        (await simRules(
          rules,
          const SimInput(domain: 'www.example.com', port: 993),
        ))
            .outboundTag,
        '代理池',
      );
      // No address field hits: miss even on a listed port.
      expect(
        (await simRules(
          rules,
          const SimInput(domain: 'www.other.org', port: 443),
        ))
            .outboundTag,
        '代理池',
      );
    });

    test('source rule-set address fields OR (domain vs ip_cidr)', () {
      final Map<String, dynamic> decoded = <String, dynamic>{
        'version': 3,
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{
            'domain_suffix': <String>['example.com'],
            'ip_cidr': <String>['203.0.113.0/24'],
          },
        ],
      };
      // IP hits, domain misses: kernel address bucket hits.
      expect(
        matchDomainInSourceRuleset(decoded, 'www.other.org', 'x',
                ip: '203.0.113.9')
            .verdict,
        RulesetVerdict.hit,
      );
      expect(
        matchDomainInSourceRuleset(decoded, 'www.other.org', 'x', ip: '8.8.8.8')
            .verdict,
        RulesetVerdict.miss,
      );
    });
  });

  group('P0-4 Clash filter regex translation', () {
    test('bare (?i) applies to the rest of the pattern', () {
      final RegExp re = compileClashFilterRegExp(r'(?i)hk|hong\s*kong');
      expect(re.hasMatch('HK 01'), isTrue);
      expect(re.hasMatch('Hong Kong 02'), isTrue);
      expect(re.hasMatch('JP 01'), isFalse);
    });

    test('bare flag mid-pattern and scoped flags keep their scope', () {
      final RegExp mid = compileClashFilterRegExp(r'HK(?i)abc');
      expect(mid.hasMatch('HKABC'), isTrue);
      expect(mid.hasMatch('hkabc'), isFalse);
      final RegExp scoped = compileClashFilterRegExp(r'(?i:hk)Ab');
      expect(scoped.hasMatch('HKAb'), isTrue);
      expect(scoped.hasMatch('HKAB'), isFalse);
      final RegExp off = compileClashFilterRegExp(r'(?i)hk(?-i)Ab');
      expect(off.hasMatch('HKAb'), isTrue);
      expect(off.hasMatch('HKAB'), isFalse);
      final RegExp inGroup = compileClashFilterRegExp(r'(x(?i)y|z)q');
      expect(inGroup.hasMatch('xYq'), isTrue);
      expect(inGroup.hasMatch('Xyq'), isFalse);
    });

    test('x and U flags are applied textually', () {
      final RegExp x = compileClashFilterRegExp('(?x) H K # city\n | J P');
      expect(x.hasMatch('HK 01'), isTrue);
      expect(x.hasMatch('JP 01'), isTrue);
      expect(x.hasMatch('H K'), isFalse);
      expect(
        compileClashFilterRegExp(r'(?U)a+').firstMatch('aaa')!.group(0),
        'a',
      );
      expect(
        compileClashFilterRegExp(r'(?U)a+?').firstMatch('aaa')!.group(0),
        'aaa',
      );
      expect(
        compileClashFilterRegExp(r'a+?').firstMatch('aaa')!.group(0),
        'a',
      );
    });

    test('RE2 constructs Dart lacks are rewritten', () {
      expect(
        compileClashFilterRegExp(r'(?P<city>hk)').hasMatch('hk 01'),
        isTrue,
      );
      expect(
        compileClashFilterRegExp(r'[[:alpha:]]+').hasMatch('HK'),
        isTrue,
      );
      expect(
        compileClashFilterRegExp(r'\pL+').hasMatch('香港'),
        isTrue,
      );
      expect(
        compileClashFilterRegExp(r'\Qa.b\E').hasMatch('a.b'),
        isTrue,
      );
      expect(
        compileClashFilterRegExp(r'\Qa.b\E').hasMatch('axb'),
        isFalse,
      );
      expect(compileClashFilterRegExp(r'[]a]').hasMatch(']'), isTrue);
      // Look-ahead (regexp2 filters use it for exclusions).
      final RegExp look = compileClashFilterRegExp(
        r'^(?!.*(剩余|过期))(?i).*hk',
      );
      expect(look.hasMatch('HK 01'), isTrue);
      expect(look.hasMatch('HK 剩余流量'), isFalse);
    });

    test('alternation branches all fold; classes gain counterparts', () {
      final RegExp alt = compileClashFilterRegExp(r'(?i)hk|jp|sg');
      expect(alt.hasMatch('HK 01'), isTrue);
      expect(alt.hasMatch('JP 01'), isTrue);
      expect(alt.hasMatch('SG 01'), isTrue);
      final RegExp cls = compileClashFilterRegExp(r'(?i)[a-z]+');
      expect(cls.hasMatch('HK01'), isTrue);
      final RegExp neg = compileClashFilterRegExp(r'(?i)^[^a]+$');
      expect(neg.hasMatch('HK'), isTrue);
      expect(neg.hasMatch('HA'), isFalse);
      final RegExp hex = compileClashFilterRegExp(r'(?i)\x48k');
      expect(hex.hasMatch('HK'), isTrue);
      expect(hex.hasMatch('hk'), isTrue);
    });

    test('m and s flags are applied textually', () {
      expect(compileClashFilterRegExp(r'(?s).').hasMatch('\n'), isTrue);
      expect(compileClashFilterRegExp(r'.').hasMatch('\n'), isFalse);
      expect(
        compileClashFilterRegExp(r'(?m)^b').hasMatch('a\nb'),
        isTrue,
      );
      expect(
        compileClashFilterRegExp(r'^b').hasMatch('a\nb'),
        isFalse,
      );
    });

    test('unsupported constructs throw instead of widening', () {
      for (final String bad in <String>[
        r'(?>hk)',
        r'(?i)[',
        r'[a-',
        r'(?z)hk',
        r'a++',
        r'(?(?=hk)yes|no)',
      ]) {
        expect(
          () => compileClashFilterRegExp(bad),
          throwsA(isA<FormatException>()),
          reason: bad,
        );
      }
    });
  });

  group('P0-4 Clash group filter import', () {
    String yaml(String groupExtra) => '''
proxies:
  - name: HK 01
    type: ss
    server: hk.example.com
    port: 8388
    cipher: aes-256-gcm
    password: secret
  - name: jp 01
    type: trojan
    server: jp.example.com
    port: 443
    password: secret
  - name: HK Backup
    type: trojan
    server: hk2.example.com
    port: 443
    password: secret
proxy-groups:
  - name: Filtered
    type: url-test
    include-all: true
$groupExtra
rules:
  - MATCH,Filtered
''';

    ExitPool poolOf(ImportOutcome outcome) =>
        outcome.profile.pools.firstWhere((p) => p.name == 'Filtered');

    List<String> namesOf(ImportOutcome outcome) => <String>[
          for (final String id in poolOf(outcome).nodeIds)
            outcome.nodes.firstWhere((n) => n.id == id).name,
        ];

    test('(?i) filter narrows instead of becoming the whole pool', () {
      final ImportOutcome outcome = applyImportMode(
        parseSubscription(yaml("    filter: '(?i)hk'")),
        ImportMode.nodesAndPolicies,
      );
      expect(namesOf(outcome), containsAll(<String>['HK 01', 'HK Backup']));
      expect(namesOf(outcome), isNot(contains('jp 01')));
      expect(poolOf(outcome).includeAll, isFalse);
    });

    test('(?i) exclude-filter keeps excluded nodes out', () {
      final ImportOutcome outcome = applyImportMode(
        parseSubscription(
          yaml("    filter: '(?i)hk'\n    exclude-filter: 'Backup|剩余'"),
        ),
        ImportMode.nodesAndPolicies,
      );
      expect(namesOf(outcome), <String>['HK 01']);
    });

    test('uncompilable filter fails closed: empty, not whole pool', () {
      final ImportOutcome outcome = applyImportMode(
        parseSubscription(yaml("    filter: '(?>hk)'")),
        ImportMode.nodesAndPolicies,
      );
      expect(poolOf(outcome).nodeIds, isEmpty);
      expect(poolOf(outcome).includeAll, isFalse);
      expect(
        outcome.warnings.join(),
        contains('不会变成全池'),
      );
    });

    test('uncompilable exclude-filter also fails closed', () {
      final ImportOutcome outcome = applyImportMode(
        parseSubscription(
          yaml("    filter: 'HK'\n    exclude-filter: '[a-'"),
        ),
        ImportMode.nodesAndPolicies,
      );
      expect(poolOf(outcome).nodeIds, isEmpty);
      expect(poolOf(outcome).includeAll, isFalse);
      expect(outcome.warnings.join(), contains('exclude-filter'));
    });
  });
}
