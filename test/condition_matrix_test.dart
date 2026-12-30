/// Every flow-class condition type, end to end: model -> compiled
/// sing-box route rule -> match simulator verdict. A condition the
/// editor offers must actually be able to hit; anything the
/// simulator cannot decide from user input is a bug, not a shrug.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/match_simulator.dart';
import 'package:skylane/core/models.dart';
import 'dart:convert';
import 'dart:io';

import 'temp_dir_cleanup.dart';

ProxyNode _node(String id) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

RoutingProfile _profile(FlowClass flowClass) => RoutingProfile(
      id: 'test',
      name: 'test',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-1',
          name: '指定池',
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
          poolId: 'pool-1',
          selectorType: SelectorType.manual,
          selectedNodeId: 'n1',
        ),
      ],
      finalPoolId: 'pool-1',
      finalDirect: true,
    );

Future<SimOutcome> _sim(FlowClass flowClass, SimInput input) {
  final RoutingProfile profile = _profile(flowClass);
  final Map<String, dynamic> config =
      compileConfig(profile, <ProxyNode>[_node('n1')]);
  return simulateCompiledConfig(config, profile, input);
}

FlowClass _class({
  List<String>? domains,
  List<String>? domainSuffixes,
  List<String>? domainKeywords,
  List<String>? domainRegexes,
  List<String>? ipCidrs,
  List<int>? ports,
  List<String>? portRanges,
  List<String>? processNames,
  List<String>? processPaths,
  List<String>? packageNames,
  List<String>? protocols,
  List<String>? networks,
  List<String>? wifiSsids,
  List<String>? sourceIpCidrs,
  List<int>? sourcePorts,
  bool? ipIsPrivate,
  FlowLogic logic = FlowLogic.or,
  bool invert = false,
}) =>
    FlowClass(
      id: 'class-test',
      name: '测试分类',
      domains: domains,
      domainSuffixes: domainSuffixes,
      domainKeywords: domainKeywords,
      domainRegexes: domainRegexes,
      ipCidrs: ipCidrs,
      ports: ports,
      portRanges: portRanges,
      processNames: processNames,
      processPaths: processPaths,
      packageNames: packageNames,
      protocols: protocols,
      networks: networks,
      wifiSsids: wifiSsids,
      sourceIpCidrs: sourceIpCidrs,
      sourcePorts: sourcePorts,
      ipIsPrivate: ipIsPrivate,
      logic: logic,
      invert: invert,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // (label, class, input) — every row must hit the test policy,
  // whose outbound is the manual pool, never the direct final.
  final List<(String, FlowClass, SimInput)> hits =
      <(String, FlowClass, SimInput)>[
    (
      'domain',
      _class(domains: const <String>['api.example.com']),
      const SimInput(domain: 'api.example.com'),
    ),
    (
      'domain_suffix',
      _class(domainSuffixes: const <String>['example.com']),
      const SimInput(domain: 'www.example.com'),
    ),
    (
      'domain_keyword',
      _class(domainKeywords: const <String>['example']),
      const SimInput(domain: 'www.example.org'),
    ),
    (
      'domain_regex',
      _class(domainRegexes: const <String>[r'^api\..*\.com$']),
      const SimInput(domain: 'api.example.com'),
    ),
    (
      'ip_cidr',
      _class(ipCidrs: const <String>['203.0.113.0/24']),
      const SimInput(ip: '203.0.113.9'),
    ),
    (
      'port',
      _class(ports: const <int>[8443]),
      const SimInput(domain: 'www.example.org', port: 8443),
    ),
    (
      'port_range',
      _class(portRanges: const <String>['8000:9000']),
      const SimInput(domain: 'www.example.org', port: 8443),
    ),
    (
      'network udp',
      _class(networks: const <String>['udp']),
      const SimInput(domain: 'www.example.org', network: 'udp'),
    ),
    (
      'protocol tls',
      _class(protocols: const <String>['tls']),
      const SimInput(domain: 'www.example.org', protocol: 'tls'),
    ),
    (
      'process_name',
      _class(processNames: const <String>['chrome']),
      const SimInput(domain: 'www.example.org', processName: 'chrome'),
    ),
    (
      'package_name',
      _class(packageNames: const <String>['com.example.fakeapp']),
      const SimInput(
          domain: 'www.example.org', packageName: 'com.example.fakeapp'),
    ),
    (
      'wifi_ssid',
      _class(wifiSsids: const <String>['HomeWiFi']),
      const SimInput(domain: 'www.example.org', wifiSsid: 'HomeWiFi'),
    ),
    (
      'source_ip_cidr',
      _class(sourceIpCidrs: const <String>['192.168.1.0/24']),
      const SimInput(domain: 'www.example.org', sourceIp: '192.168.1.9'),
    ),
    (
      'source_port',
      _class(sourcePorts: const <int>[5353]),
      const SimInput(domain: 'www.example.org', sourcePort: 5353),
    ),
    (
      'process_path',
      _class(processPaths: const <String>['/usr/bin/chrome']),
      const SimInput(domain: 'www.example.org', processPath: '/usr/bin/chrome'),
    ),
    (
      'ip_is_private (system direct wins, by design)',
      _class(ipIsPrivate: true),
      const SimInput(ip: '192.168.1.9'),
    ),
    (
      'AND suffix+package',
      _class(
        domainSuffixes: const <String>['example.com'],
        packageNames: const <String>['com.example.fakeapp'],
        logic: FlowLogic.and,
      ),
      const SimInput(
          domain: 'www.example.com', packageName: 'com.example.fakeapp'),
    ),
    (
      'OR suffix+package (package only)',
      _class(
        domainSuffixes: const <String>['example.com'],
        packageNames: const <String>['com.example.fakeapp'],
      ),
      const SimInput(
          domain: 'other.example.org', packageName: 'com.example.fakeapp'),
    ),
    (
      'invert suffix',
      _class(domainSuffixes: const <String>['example.com'], invert: true),
      const SimInput(domain: 'other.example.org'),
    ),
  ];

  for (final (String label, FlowClass flowClass, SimInput input) in hits) {
    test('condition hits: $label', () async {
      final SimOutcome out = await _sim(flowClass, input);
      expect(out.hit, isNotNull, reason: label);
      if (label.startsWith('ip_is_private')) {
        // The compiler's system private-IP direct rule precedes
        // every policy: a private-IP policy cannot reroute LAN
        // traffic to a proxy. Assert that honestly instead of
        // pretending the condition executed.
        expect(out.outboundTag, 'direct', reason: label);
        expect(out.hit!.rule['ip_is_private'], isTrue, reason: label);
      } else {
        expect(out.outboundTag, isNot('direct'), reason: label);
      }
      expect(out.hit!.detail, isNot('条件不匹配'), reason: label);
    });
  }

  test('app-only input (no domain) judges the app policy exit', () async {
    final SimOutcome out = await _sim(
      _class(packageNames: const <String>['com.example.fakeapp']),
      const SimInput(packageName: 'com.example.fakeapp'),
    );
    expect(out.hit, isNotNull);
    expect(out.outboundTag, isNot('direct'));
    expect(out.notes.join(), contains('只按应用判定'));
  });

  test('new app class policy is not shadowed by broad preset policies',
      () async {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    engine.setNodes(<ProxyNode>[_node('hk1'), _node('jp1')]);
    engine.selectPreset('preset-daily');
    // Simulate a profile whose priorities were renumbered by an
    // earlier reorder/edit (the state most real users are in).
    final List<FlowPolicy> renumbered = <FlowPolicy>[
      for (int i = 0; i < engine.profile.policies.length; i++)
        engine.profile.policies[i]
            .copyWith(priority: (engine.profile.policies.length - i) * 10),
    ];
    engine.applyProfile(engine.profile.copyWith(policies: renumbered));

    engine.addFlowClassPolicy(FlowClass(
      id: 'class-fakeapp',
      name: '指定应用',
      packageNames: const <String>['com.example.fakeapp'],
    ));
    final FlowPolicy added =
        engine.profile.policies.firstWhere((FlowPolicy p) => p.name == '指定应用');
    // Point it at a pool with a manual node, like the user did.
    engine.updatePolicy(added.id, poolId: engine.profile.pools.first.id);

    final Map<String, dynamic> config = engine.compiledConfigForSimulation();
    final SimOutcome out = await simulateCompiledConfig(
      config,
      engine.profile,
      const SimInput(
        domain: 'www.bilibili.com',
        port: 443,
        network: 'tcp',
        protocol: 'tls',
        packageName: 'com.example.fakeapp',
        resolvedIps: <String>['203.0.113.9'],
      ),
    );
    expect(out.hit, isNotNull);
    expect(out.certain, isTrue,
        reason: 'no earlier rule may claim or cloud the app rule; '
            'unknownBefore=${out.unknownBefore.map((s) => s.rule)}');
    expect(out.hit!.rule['package_name'], <String>['com.example.fakeapp'],
        reason: 'app rule must win over CN-direct/category rules; '
            'hit was ${out.hit!.rule}');
  });

  test('condition hits: rule_set (cached source)', () async {
    final Directory dir =
        await Directory.systemTemp.createTemp('condition_matrix');
    addTearDown(() => dir.deleteTemp());
    final File f = File('${dir.path}/set.json');
    await f.writeAsString(jsonEncode(<String, dynamic>{
      'version': 3,
      'rules': <Map<String, dynamic>>[
        <String, dynamic>{
          'domain_suffix': <String>['example.com'],
        },
      ],
    }));
    final RoutingProfile profile = _profile(FlowClass(
      id: 'class-test',
      name: '测试分类',
      ruleSetTags: const <String>['geosite-test'],
    )).copyWith(ruleSets: <RuleSetRef>[
      RuleSetRef(tag: 'geosite-test', path: f.path, format: 'source'),
    ]);
    final Map<String, dynamic> config =
        compileConfig(profile, <ProxyNode>[_node('n1')]);
    final SimOutcome out = await simulateCompiledConfig(
        config, profile, const SimInput(domain: 'www.example.com'));
    expect(out.hit, isNotNull);
    expect(out.outboundTag, isNot('direct'));
    expect(out.hit!.rule['rule_set'], contains('geosite-test'));
  });

  test('AND app+suffix near miss explains why package falls to final',
      () async {
    final SimOutcome out = await _sim(
      _class(
        domainSuffixes: const <String>['example.com'],
        packageNames: const <String>['com.example.fakeapp'],
        logic: FlowLogic.and,
      ),
      const SimInput(
        domain: 'openai.com',
        packageName: 'com.example.fakeapp',
      ),
    );
    expect(out.hit, isNull);
    expect(out.outboundTag, isNot('AI 服务出口'));
    expect(out.notes.join('\n'), contains('全部命中'));
    expect(out.notes.join('\n'), contains('域名后缀 example.com'));
    expect(out.notes.join('\n'), contains('任一命中'));
  });

  test('package with no enabled app policy explains the miss', () async {
    final SimOutcome out = await _sim(
      _class(domainSuffixes: const <String>['example.com']),
      const SimInput(
        domain: 'openai.com',
        packageName: 'com.example.fakeapp',
      ),
    );
    expect(out.notes.join('\n'), contains('没有任何已启用策略包含应用包名'));
  });

  test('new rule placement is exactly where the user chose', () {
    FlowPolicy pol(String id, {bool catchAll = false}) => FlowPolicy(
          id: id,
          name: id,
          flowClass: FlowClass(
            id: 'class-$id',
            name: id,
            domainSuffixes: catchAll ? const <String>[] : <String>['$id.com'],
          ),
        );
    final List<FlowPolicy> policies = <FlowPolicy>[
      pol('policy-ads'),
      pol('policy-private'),
      pol('policy-cn'),
      pol('policy-ai'),
      pol('policy-final', catchAll: true),
    ];
    expect(newRulePlacementIndex(policies, NewRulePlacement.first), 0);
    expect(newRulePlacementIndex(policies, NewRulePlacement.beforeCn), 2);
    expect(newRulePlacementIndex(policies, NewRulePlacement.afterCn), 3);
    // End means before the trailing catch-all, so it can still hit.
    expect(newRulePlacementIndex(policies, NewRulePlacement.end), 4);
  });
}
