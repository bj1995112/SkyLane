import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';

void main() {
  RoutingProfile profileWith(FlowClass c, {int priority = 0}) {
    return RoutingProfile(
      id: 'p',
      name: 'p',
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol-1',
          name: '测试',
          flowClass: c,
          poolId: 'pool-proxy',
          priority: priority,
        ),
      ],
      pools: <ExitPool>[proxyPool()],
      ruleSets: const <RuleSetRef>[
        RuleSetRef(tag: 'geosite-openai', url: 'https://example.com/a.srs'),
      ],
      finalPoolId: 'pool-proxy',
    );
  }

  List<Map<String, dynamic>> rulesOf(RoutingProfile p) {
    final Map<String, dynamic> config = compileConfig(p, const <ProxyNode>[]);
    return ((config['route'] as Map<String, dynamic>)['rules'] as List)
        .cast<Map<String, dynamic>>();
  }

  test('OR logic splits condition groups into separate rules', () {
    final rules = rulesOf(profileWith(FlowClass(
      id: 'c',
      name: 'AI',
      ruleSetTags: const <String>['geosite-openai'],
      domainSuffixes: const <String>['claude.ai'],
      ports: const <int>[993],
    )));
    final List<Map<String, dynamic>> mine = rules
        .where((Map<String, dynamic> r) =>
            r.containsKey('rule_set') ||
            r.containsKey('domain_suffix') ||
            // port 53 is the DNS hijack rule, not this policy.
            (r.containsKey('port') && r['action'] != 'hijack-dns'))
        .toList();
    expect(mine, hasLength(3));
    expect(mine.every((Map<String, dynamic> r) => r.length <= 3), isTrue);
  });

  test('AND logic keeps one combined rule', () {
    final rules = rulesOf(profileWith(FlowClass(
      id: 'c',
      name: '工作',
      domainSuffixes: const <String>['corp.example'],
      wifiSsids: const <String>['OfficeWiFi'],
      logic: FlowLogic.and,
    )));
    final List<Map<String, dynamic>> mine = rules
        .where((Map<String, dynamic> r) => r.containsKey('wifi_ssid'))
        .toList();
    expect(mine, hasLength(1));
    expect(mine.single['domain_suffix'], <String>['corp.example']);
  });

  test('new dimensions compile to sing-box fields', () {
    final rules = rulesOf(profileWith(FlowClass(
      id: 'c',
      name: '全维度',
      wifiSsids: const <String>['Home'],
      sourceIpCidrs: const <String>['192.168.1.0/24'],
      sourcePorts: const <int>[53],
      ipIsPrivate: false,
      logic: FlowLogic.and,
    )));
    final Map<String, dynamic> rule = rules
        .firstWhere((Map<String, dynamic> r) => r.containsKey('wifi_ssid'));
    expect(rule['source_ip_cidr'], <String>['192.168.1.0/24']);
    expect(rule['source_port'], <int>[53]);
    expect(rule['ip_is_private'], isFalse);
  });

  test('priority sorts policies, higher first, stable on ties', () {
    final RoutingProfile base = profileWith(
      FlowClass(
          id: 'c', name: '低', domainSuffixes: const <String>['low.example']),
    );
    final RoutingProfile p = base.copyWith(policies: <FlowPolicy>[
      ...base.policies,
      FlowPolicy(
        id: 'pol-2',
        name: '高',
        flowClass: FlowClass(
            id: 'c2',
            name: '高',
            domainSuffixes: const <String>['high.example']),
        poolId: 'pool-proxy',
        priority: 10,
      ),
    ]);
    final List<Map<String, dynamic>> rules = rulesOf(p)
        .where((Map<String, dynamic> r) => r.containsKey('domain_suffix'))
        .toList();
    expect(rules.first['domain_suffix'], <String>['high.example']);
  });

  test('flow class json round-trips logic and new fields', () {
    final FlowClass c = FlowClass(
      id: 'c',
      name: 'x',
      wifiSsids: const <String>['Home'],
      sourcePorts: const <int>[53],
      ipIsPrivate: true,
      logic: FlowLogic.and,
    );
    final FlowClass back = FlowClass.fromJson(c.toJson());
    expect(back.logic, FlowLogic.and);
    expect(back.wifiSsids, <String>['Home']);
    expect(back.sourcePorts, <int>[53]);
    expect(back.ipIsPrivate, isTrue);
    // Legacy JSON without logic defaults to OR.
    final Map<String, dynamic> legacy = c.toJson()..remove('logic');
    expect(FlowClass.fromJson(legacy).logic, FlowLogic.or);
  });

  test('recommended preset has expanded classes', () {
    final RoutingProfile p = recommendedProfile();
    final List<String> names =
        p.policies.map((FlowPolicy e) => e.name).toList();
    expect(names, containsAll(<String>['通讯', '娱乐', '邮件服务', 'P2P 直连']));
    expect(p.ruleSets.map((RuleSetRef r) => r.tag),
        contains('geosite-category-communication'));
  });
}
