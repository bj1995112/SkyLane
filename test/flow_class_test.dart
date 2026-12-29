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
    // Built-in rules also carry ports (53 hijack-dns, 853 DoT
    // reject), so match this policy's exact conditions instead
    // of any port rule.
    final List<Map<String, dynamic>> mine = rules
        .where((Map<String, dynamic> r) =>
            (r['rule_set'] as List?)?.contains('geosite-openai') == true ||
            (r['domain_suffix'] as List?)?.contains('claude.ai') == true ||
            (r['port'] as List?)?.contains(993) == true)
        .toList();
    expect(mine, hasLength(3));
    expect(mine.every((Map<String, dynamic> r) => r.length <= 3), isTrue);
    // Each OR group is its own rule: no rule combines two groups.
    expect(
      mine.every((Map<String, dynamic> r) =>
          <String>['rule_set', 'domain_suffix', 'port']
              .where(r.containsKey)
              .length ==
          1),
      isTrue,
    );
    // The built-in DoT block is still there, separate from the policy.
    expect(
      rules.any((Map<String, dynamic> r) =>
          (r['port'] as List?)?.contains(853) == true &&
          r['action'] == 'reject'),
      isTrue,
    );
  });

  test('AND logic keeps one combined logical rule', () {
    final rules = rulesOf(profileWith(FlowClass(
      id: 'c',
      name: '工作',
      domainSuffixes: const <String>['corp.example'],
      wifiSsids: const <String>['OfficeWiFi'],
      logic: FlowLogic.and,
    )));
    // One logical rule nesting one sub-rule per condition group:
    // a flat default rule would let the kernel OR its address
    // fields instead of AND-ing every group.
    final List<Map<String, dynamic>> mine = rules
        .where((Map<String, dynamic> r) => r['type'] == 'logical')
        .toList();
    expect(mine, hasLength(1));
    expect(mine.single['mode'], 'and');
    expect(mine.single['rules'], <Map<String, dynamic>>[
      <String, dynamic>{
        'domain_suffix': <String>['corp.example'],
      },
      <String, dynamic>{
        'wifi_ssid': <String>['OfficeWiFi'],
      },
    ]);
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
    final Map<String, dynamic> rule =
        rules.firstWhere((Map<String, dynamic> r) => r['type'] == 'logical');
    expect(rule['mode'], 'and');
    final List<Map<String, dynamic>> subs =
        (rule['rules'] as List).cast<Map<String, dynamic>>();
    Map<String, dynamic> sub(String field) =>
        subs.firstWhere((Map<String, dynamic> r) => r.containsKey(field));
    expect(sub('wifi_ssid')['wifi_ssid'], <String>['Home']);
    expect(sub('source_ip_cidr')['source_ip_cidr'], <String>['192.168.1.0/24']);
    expect(sub('source_port')['source_port'], <int>[53]);
    expect(sub('ip_is_private')['ip_is_private'], isFalse);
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
