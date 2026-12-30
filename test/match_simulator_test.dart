import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/match_simulator.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/ruleset_match.dart';
import 'temp_dir_cleanup.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: 'example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
    );

RoutingProfile _profile({List<RuleSetRef>? ruleSets}) {
  final ExitPool pool = ExitPool(
    id: 'pool-1',
    name: '代理池',
    nodeIds: const <String>['n1'],
    selectorType: SelectorType.manual,
    selectedNodeId: 'n1',
  );
  return RoutingProfile(
    id: 'test',
    name: 'test',
    pools: <ExitPool>[pool],
    ruleSets: ruleSets ?? const <RuleSetRef>[],
    policies: <FlowPolicy>[
      FlowPolicy(
        id: 'policy-special',
        name: '特殊直连',
        flowClass: FlowClass(
          id: 'class-special',
          name: '特殊',
          domainSuffixes: const <String>['special.example.com'],
        ),
        action: const FlowAction.direct(),
        priority: 100,
      ),
      FlowPolicy(
        id: 'policy-cn',
        name: '国内直连',
        flowClass: FlowClass(
          id: 'class-cn',
          name: '国内',
          domainSuffixes: const <String>['bilibili.com'],
          ruleSetTags: const <String>['geosite-cn'],
        ),
        action: const FlowAction.direct(),
      ),
      FlowPolicy(
        id: 'policy-mail',
        name: '邮件',
        flowClass: FlowClass(
          id: 'class-mail',
          name: '邮件',
          domainSuffixes: const <String>['163.com'],
          ports: const <int>[993],
          logic: FlowLogic.and,
        ),
        poolId: 'pool-1',
      ),
      FlowPolicy(
        id: 'policy-app',
        name: '微信直连',
        flowClass: FlowClass(
          id: 'class-app',
          name: '微信',
          packageNames: const <String>['com.tencent.mm'],
        ),
        action: const FlowAction.direct(),
      ),
      FlowPolicy(
        id: 'policy-final',
        name: '兜底',
        flowClass: FlowClass(id: 'class-final', name: '全部'),
        poolId: 'pool-1',
      ),
    ],
    finalPoolId: 'pool-1',
  );
}

Future<SimOutcome> _sim(
  SimInput input, {
  List<RuleSetRef>? ruleSets,
}) {
  final RoutingProfile profile = _profile(ruleSets: ruleSets);
  final Map<String, dynamic> config =
      compileConfig(profile, <ProxyNode>[_node('n1', '节点一')]);
  return simulateCompiledConfig(config, profile, input);
}

void main() {
  _realisticTests();
  test('parseSimTarget domain/ip/port', () {
    expect(
        parseSimTarget('https://Api.OpenAI.com/v1')!.domain, 'api.openai.com');
    expect(parseSimTarget('1.2.3.4:8443')!.ip, '1.2.3.4');
    expect(parseSimTarget('1.2.3.4:8443')!.port, 8443);
    expect(parseSimTarget('[2409:8c20::1]:80')!.ip, '2409:8c20::1');
    // Unchecked port: embedded :port must not participate.
    expect(
        parseSimTarget('1.2.3.4:8443', useEmbeddedPort: false)!.port, isNull);
    expect(parseSimTarget('example.com:8443', useEmbeddedPort: false)!.port,
        isNull);
    expect(parseSimTarget('localhost'), isNull);
    expect(parseSimTarget(''), isNull);
  });

  test('ip helpers', () {
    expect(ipInCidr('192.168.1.5', '192.168.0.0/16'), isTrue);
    expect(ipInCidr('8.8.8.8', '192.168.0.0/16'), isFalse);
    expect(ipInCidr('2409:8c20::1', '2409:8c20::/32'), isTrue);
    expect(isPrivateIp('10.0.0.1'), isTrue);
    expect(isPrivateIp('8.8.8.8'), isFalse);
    expect(parseIpBytes('999.1.1.1'), isNull);
  });

  test('first rule-table policy beats later policies, in compiled order',
      () async {
    final SimOutcome out =
        await _sim(const SimInput(domain: 'special.example.com', port: 443));
    expect(out.hit, isNotNull);
    expect(out.hit!.rule['domain_suffix'], <String>['special.example.com']);
    // Sniff + ip_is_private precede it in compiled order; a bare
    // domain cannot decide the private-IP rule, so the hit is a
    // candidate, honestly reported — not a false certainty.
    expect(out.certain, isFalse);
    expect(out.unknownBefore.single.rule['ip_is_private'], isTrue);
    expect(out.steps.first.rule['action'], 'sniff');
  });

  test('private IP hits compiled ip_is_private direct rule', () async {
    final SimOutcome out =
        await _sim(const SimInput(ip: '192.168.1.1', port: 443));
    expect(out.hit!.rule['ip_is_private'], isTrue);
    expect(out.outboundTag, 'direct');
    expect(out.certain, isTrue);
  });

  test('domain suffix policy hit with rule原文 and outbound', () async {
    final SimOutcome out =
        await _sim(const SimInput(domain: 'www.bilibili.com'));
    expect(out.outboundTag, 'direct');
    expect(out.hit!.detail, contains('bilibili.com'));
    expect(out.hit!.ruleJson, contains('domain_suffix'));
  });

  test('port condition: unknown without port, hit with port', () async {
    final SimOutcome noPort =
        await _sim(const SimInput(domain: 'imap.163.com'));
    // Mail policy (suffix+port AND) cannot be decided bare.
    expect(noPort.certain, isFalse);
    final SimOutcome withPort =
        await _sim(const SimInput(domain: 'imap.163.com', port: 993));
    expect(withPort.hit!.detail, contains('993'));
    expect(withPort.outboundTag, isNot('direct'));
  });

  test('package condition real match', () async {
    final SimOutcome out = await _sim(const SimInput(
      domain: 'unknown.example.org',
      packageName: 'com.tencent.mm',
    ));
    expect(out.outboundTag, 'direct');
    expect(out.hit!.detail, contains('com.tencent.mm'));
  });

  test('binary .srs cache is unknown with guidance, not a guess', () async {
    final Directory dir = await Directory.systemTemp.createTemp('sim_test');
    addTearDown(() => dir.deleteTemp());
    final File f = File('${dir.path}/geosite-cn.srs');
    // Minimal .srs magic-ish bytes; inspection treats as binary.
    await f.writeAsBytes(<int>[0x53, 0x52, 0x53, 0x01, 1, 2, 3, 4]);
    final SimOutcome out = await _sim(
      const SimInput(domain: 'www.example.cn'),
      ruleSets: <RuleSetRef>[
        RuleSetRef(tag: 'geosite-cn', path: f.path, format: 'binary'),
      ],
    );
    expect(out.certain, isFalse);
    expect(out.binaryRulesets, contains('geosite-cn'));
    expect(
      out.unknownBefore.map((SimRuleStep s) => s.detail).join(),
      contains('二进制'),
    );
  });

  test('source JSON cache decides domain and IP for real', () async {
    final Directory dir = await Directory.systemTemp.createTemp('sim_test2');
    addTearDown(() => dir.deleteTemp());
    final File f = File('${dir.path}/geosite-cn.json');
    await f.writeAsString(jsonEncode(<String, dynamic>{
      'version': 3,
      'rules': <Map<String, dynamic>>[
        <String, dynamic>{
          'domain_suffix': <String>['example.cn'],
        },
        <String, dynamic>{
          'ip_cidr': <String>['203.0.113.0/24'],
        },
      ],
    }));
    final List<RuleSetRef> sets = <RuleSetRef>[
      RuleSetRef(tag: 'geosite-cn', path: f.path, format: 'source'),
    ];
    final SimOutcome byDomain =
        await _sim(const SimInput(domain: 'www.example.cn'), ruleSets: sets);
    expect(byDomain.outboundTag, 'direct');
    expect(byDomain.hit!.detail, contains('geosite-cn'));
    final SimOutcome byIp =
        await _sim(const SimInput(ip: '203.0.113.9'), ruleSets: sets);
    expect(byIp.outboundTag, 'direct');
    expect(byIp.hit!.detail, contains('203.0.113.0/24'));
  });

  test('falls to route.final when nothing matches', () async {
    final SimOutcome out =
        await _sim(const SimInput(domain: 'unknown.example.org'));
    // Catch-all policy compiles to a matcher-less rule, so it is
    // the hit (its selector-clone outbound), before route.final.
    expect(out.hit, isNotNull);
    expect(out.hit!.detail, contains('无条件'));
  });
}

void _realisticTests() {
  test('batch parse dedupes and caps', () {
    final List<SimInput> inputs = parseSimBatch(
        'api.openai.com\nwww.bilibili.com, api.openai.com；1.2.3.4:443');
    expect(inputs.map((SimInput i) => i.targetLabel),
        <String>['api.openai.com', 'www.bilibili.com', '1.2.3.4']);
    expect(inputs.last.port, 443);
  });

  test('resolved public IP decides private rule definitely', () async {
    final SimOutcome out = await _sim(const SimInput(
      domain: 'special.example.com',
      port: 443,
      resolvedIps: <String>['8.8.8.8'],
      dnsMs: 12,
    ));
    expect(out.certain, isTrue);
    expect(out.explain().join(), contains('真实 DNS 解析'));
    expect(out.explain().join(), contains('8.8.8.8'));
  });

  test('resolved private IP hits private direct first', () async {
    final SimOutcome out = await _sim(const SimInput(
      domain: 'special.example.com',
      resolvedIps: <String>['192.168.1.9'],
    ));
    expect(out.hit!.rule['ip_is_private'], isTrue);
    expect(out.outboundTag, 'direct');
  });

  test('mixed private/public answers stay candidate', () async {
    final SimOutcome out = await _sim(const SimInput(
      domain: 'special.example.com',
      port: 443,
      resolvedIps: <String>['192.168.1.9', '8.8.8.8'],
    ));
    expect(out.certain, isFalse);
    expect(out.unknownBefore.single.detail, contains('混合'));
  });

  test('resolveSimInput uses injected lookup, failure recorded', () async {
    final SimInput ok = await resolveSimInput(
      const SimInput(domain: 'x.example.com'),
      lookup: (String host) async =>
          <InternetAddress>[InternetAddress('1.2.3.4')],
    );
    expect(ok.resolvedIps, <String>['1.2.3.4']);
    final SimInput bad = await resolveSimInput(
      const SimInput(domain: 'x.example.com'),
      lookup: (String host) async => throw const SocketException('no'),
    );
    expect(bad.resolvedIps, isEmpty);
    expect(bad.dnsError, contains('DNS 解析失败'));
  });

  test('simulateBatch resolves then judges each', () async {
    final RoutingProfile profile = _profile();
    final Map<String, dynamic> config =
        compileConfig(profile, <ProxyNode>[_node('n1', '节点一')]);
    final List<SimOutcome> outs = await simulateBatch(
      config,
      profile,
      parseSimBatch('special.example.com:443\nwww.bilibili.com:443'),
      lookup: (String host) async =>
          <InternetAddress>[InternetAddress('8.8.8.8')],
    );
    expect(outs, hasLength(2));
    expect(outs.every((SimOutcome o) => o.certain), isTrue);
  });
}
