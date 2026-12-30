import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/compiler.dart' show compileConfig;
import 'package:skylane/core/models.dart';
import 'package:skylane/core/ruleset_match.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/dns_trace.dart';
import 'package:skylane/ui/widgets/dns_trace_panel.dart';

RoutingProfile _profile({DnsSettings dns = const DnsSettings()}) {
  return RoutingProfile(
    id: 'p',
    name: '测试',
    dns: dns,
    pools: <ExitPool>[
      ExitPool(id: 'p1', name: '默认池', nodeIds: <String>['n1']),
    ],
    finalPoolId: 'p1',
    ruleSets: <RuleSetRef>[
      const RuleSetRef(tag: 'geosite-cn'),
      const RuleSetRef(tag: 'geoip-cn'),
    ],
  );
}

List<ProxyNode> _nodes() => <ProxyNode>[
      ProxyNode(
        id: 'n1',
        name: '节点甲',
        protocol: ProxyProtocol.vless,
        server: 'node.example.net',
        port: 443,
      ),
    ];

/// 与 compiler._dns 同形状的手工配置（服务器表 + 规则）。
Map<String, dynamic> _config(List<Map<String, dynamic>> dnsRules) {
  return <String, dynamic>{
    'dns': <String, dynamic>{
      'servers': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'https',
          'tag': 'dns-remote',
          'server': 'dns.google',
          'path': '/dns-query',
          'detour': '默认池',
        },
        <String, dynamic>{
          'type': 'https',
          'tag': 'dns-direct',
          'server': 'dns.alidns.com',
          'path': '/dns-query',
        },
        <String, dynamic>{'type': 'local', 'tag': 'dns-local'},
        <String, dynamic>{
          'type': 'fakeip',
          'tag': 'dns-fake',
          'inet4_range': '198.18.0.0/15',
          'inet6_range': 'fc00::/18',
        },
      ],
      'rules': dnsRules,
      'final': 'dns-remote',
      'strategy': 'prefer_ipv4',
    },
    'route': <String, dynamic>{
      'rules': <Map<String, dynamic>>[
        <String, dynamic>{
          'domain_suffix': <String>['example.com'],
          'action': 'route',
          'outbound': '默认池',
        },
      ],
      'final': '默认池',
    },
  };
}

class _FakeResolver {
  _FakeResolver(this.answers);
  final Map<DnsMeasureKind, DnsMeasuredAnswer> answers;
  final List<DnsMeasureRequest> requests = <DnsMeasureRequest>[];

  Future<DnsMeasuredAnswer> call(DnsMeasureRequest request) async {
    requests.add(request);
    return answers[request.kind] ?? const DnsMeasuredAnswer(error: '未配置的假应答');
  }
}

void main() {
  group('DNS 规则推导', () {
    test('本地后缀命中 dns-local 且确定', () async {
      final DnsDerivation d = await deriveDnsServer(
        config: _config(<Map<String, dynamic>>[
          <String, dynamic>{
            'domain_suffix': <String>['local', 'lan'],
            'action': 'route',
            'server': 'dns-local',
          },
          <String, dynamic>{
            'query_type': <String>['A', 'AAAA'],
            'action': 'route',
            'server': 'dns-fake',
          },
        ]),
        profile: _profile(),
        domain: 'router.lan',
        queryType: 'A',
      );
      expect(d.serverTag, 'dns-local');
      expect(d.certain, isTrue);
      expect(d.rejected, isFalse);
    });

    test('AAAA 拒绝规则只拦 AAAA，A 落到 FakeIP', () async {
      final Map<String, dynamic> config = _config(<Map<String, dynamic>>[
        <String, dynamic>{
          'query_type': <String>['AAAA'],
          'action': 'reject',
        },
        <String, dynamic>{
          'query_type': <String>['A'],
          'action': 'route',
          'server': 'dns-fake',
        },
      ]);
      final DnsDerivation aaaa = await deriveDnsServer(
        config: config,
        profile: _profile(),
        domain: 'example.com',
        queryType: 'AAAA',
      );
      expect(aaaa.rejected, isTrue);
      expect(aaaa.serverTag, isNull);
      final DnsDerivation a = await deriveDnsServer(
        config: config,
        profile: _profile(),
        domain: 'example.com',
        queryType: 'A',
      );
      expect(a.serverTag, 'dns-fake');
      expect(a.certain, isTrue);
    });

    test('规则集命中走直连 DoH；缓存未知降级为候选', () async {
      final Map<String, dynamic> config = _config(<Map<String, dynamic>>[
        <String, dynamic>{
          'rule_set': <String>['geosite-cn'],
          'action': 'route',
          'server': 'dns-direct',
        },
        <String, dynamic>{
          'query_type': <String>['A', 'AAAA'],
          'action': 'route',
          'server': 'dns-fake',
        },
      ]);
      final DnsDerivation hit = await deriveDnsServer(
        config: config,
        profile: _profile(),
        domain: 'www.example.cn',
        queryType: 'A',
        rulesetMatcher: (RuleSetRef ref, {String? domain, String? ip}) async =>
            const DomainVerdict(RulesetVerdict.hit, '命中规则集 geosite-cn'),
      );
      expect(hit.serverTag, 'dns-direct');
      expect(hit.certain, isTrue);

      final DnsDerivation unknown = await deriveDnsServer(
        config: config,
        profile: _profile(),
        domain: 'www.example.cn',
        queryType: 'A',
        rulesetMatcher: (RuleSetRef ref, {String? domain, String? ip}) async =>
            const DomainVerdict(
                RulesetVerdict.unknown, '规则集 geosite-cn 尚未下载缓存'),
      );
      // 后面的 FakeIP 规则确定命中，但更靠前的规则判不了，
      // 只能是候选，不冒充确定。
      expect(unknown.serverTag, 'dns-fake');
      expect(unknown.certain, isFalse);
    });

    test('fallback 回包条件：无回包待定，带实测回包可判定', () async {
      final Map<String, dynamic> config = _config(<Map<String, dynamic>>[
        <String, dynamic>{
          'query_type': <String>['A'],
          'action': 'evaluate',
          'server': 'dns-direct',
          'timeout': '2s',
        },
        <String, dynamic>{
          'match_response': true,
          'rule_set': <String>['geoip-cn'],
          'action': 'route',
          'server': 'dns-direct',
        },
        <String, dynamic>{
          'query_type': <String>['A'],
          'action': 'route',
          'server': 'dns-fake',
        },
      ]);
      Future<DomainVerdict> matcher(RuleSetRef ref,
              {String? domain, String? ip}) async =>
          ip == '203.0.113.9'
              ? const DomainVerdict(RulesetVerdict.hit, '命中规则集 geoip-cn')
              : const DomainVerdict(RulesetVerdict.miss, '');

      final DnsDerivation pending = await deriveDnsServer(
        config: config,
        profile: _profile(),
        domain: 'unlisted.example.net',
        queryType: 'A',
        rulesetMatcher: matcher,
      );
      expect(pending.fallbackPending, isTrue);
      expect(pending.certain, isFalse);
      expect(pending.serverTag, 'dns-fake');

      final DnsDerivation decided = await deriveDnsServer(
        config: config,
        profile: _profile(),
        domain: 'unlisted.example.net',
        queryType: 'A',
        responseIps: const <String>['203.0.113.9'],
        rulesetMatcher: matcher,
      );
      expect(decided.serverTag, 'dns-direct');
      expect(decided.certain, isTrue);
      expect(decided.usedResponseIps, isTrue);
    });

    test('真实编译配置形状：.local 走本地解析器，普通域名走 FakeIP', () async {
      final RoutingProfile profile = _profile();
      final Map<String, dynamic> config = compileConfig(profile, _nodes());
      final DnsDerivation local = await deriveDnsServer(
        config: config,
        profile: profile,
        domain: 'nas.local',
        queryType: 'A',
        rulesetMatcher: (RuleSetRef ref, {String? domain, String? ip}) async =>
            const DomainVerdict(RulesetVerdict.miss, ''),
      );
      expect(local.serverTag, 'dns-local');
      expect(local.certain, isTrue);

      final DnsDerivation fake = await deriveDnsServer(
        config: config,
        profile: profile,
        domain: 'example.com',
        queryType: 'A',
        rulesetMatcher: (RuleSetRef ref, {String? domain, String? ip}) async =>
            const DomainVerdict(RulesetVerdict.miss, ''),
      );
      expect(fake.serverTag, 'dns-fake');
    });
  });

  group('FakeIP 网段判定', () {
    test('配置网段内 / 基准段 / 真实地址 / 关闭 FakeIP', () {
      const DnsSettings dns = DnsSettings();
      expect(classifyFakeIp('198.18.0.9', dns), FakeIpClass.fake);
      expect(classifyFakeIp('198.19.255.1', dns), FakeIpClass.fake);
      expect(classifyFakeIp('fc00::1', dns), FakeIpClass.fake);
      expect(classifyFakeIp('203.0.113.7', dns), FakeIpClass.real);
      expect(classifyFakeIp('2001:db8::1', dns), FakeIpClass.real);
      // 自定义网段时，基准段地址不再算本配置的 FakeIP。
      const DnsSettings custom = DnsSettings(
        fakeIpInet4Range: '10.99.0.0/16',
      );
      expect(classifyFakeIp('10.99.0.3', custom), FakeIpClass.fake);
      expect(classifyFakeIp('198.18.0.9', custom), FakeIpClass.benchmarkRange);
      const DnsSettings off = DnsSettings(fakeIpEnabled: false);
      expect(classifyFakeIp('198.18.0.9', off), FakeIpClass.benchmarkRange);
    });
  });

  group('DoH wireformat', () {
    test('查询报文与应答解析（压缩指针 / A / AAAA / CNAME）', () {
      final List<int> query = buildDnsQuery('example.com', 1, 0x1234);
      expect(query.sublist(0, 2), <int>[0x12, 0x34]);
      expect(query[2] & 0x01, 1); // RD

      // 手工应答：question example.com A，answer 用指针指回
      // question 名，含 CNAME + A + AAAA 三条。
      final List<int> resp = <int>[
        0x12, 0x34, 0x81, 0x80,
        0x00, 0x01, 0x00, 0x03, 0x00, 0x00, 0x00, 0x00,
        7, ...'example'.codeUnits, 3, ...'com'.codeUnits, 0,
        0x00, 0x01, 0x00, 0x01,
        // CNAME -> cdn.example.net（不压缩）
        0xc0, 0x0c, 0x00, 0x05, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x3c, 0x00, 0x11,
        3, ...'cdn'.codeUnits, 7, ...'example'.codeUnits,
        3, ...'net'.codeUnits, 0,
        // A 203.0.113.7
        0xc0, 0x0c, 0x00, 0x01, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x3c, 0x00, 0x04, 203, 0, 113, 7,
        // AAAA 2001:db8::1
        0xc0, 0x0c, 0x00, 0x1c, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x3c, 0x00, 0x10,
        0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1,
      ];
      final parsed = parseDnsResponse(resp);
      expect(parsed.rcode, 0);
      expect(parsed.addresses,
          containsAll(<String>['203.0.113.7', '2001:db8::1']));
      expect(parsed.cnames, <String>['cdn.example.net']);
      expect(
          () => parseDnsResponse(resp.sublist(0, 20)), throwsFormatException);
    });
  });

  group('解析链组装（假 resolver）', () {
    test('直连 DoH 链：推导 + 双路实测 + 真实 IP + 出口池与当前节点', () async {
      final _FakeResolver fake =
          _FakeResolver(<DnsMeasureKind, DnsMeasuredAnswer>{
        DnsMeasureKind.system: const DnsMeasuredAnswer(
          addresses: <String>['203.0.113.7'],
          ms: 12,
        ),
        DnsMeasureKind.dohDirect: const DnsMeasuredAnswer(
          addresses: <String>['203.0.113.7'],
          cnames: <String>['cdn.example.cn'],
          ms: 30,
        ),
      });
      final DnsTraceResult result = await runDnsTrace(
        domain: 'www.example.cn',
        config: _config(<Map<String, dynamic>>[
          <String, dynamic>{
            'domain_suffix': <String>['example.cn'],
            'action': 'route',
            'server': 'dns-direct',
          },
        ]),
        profile: _profile(),
        nodes: _nodes(),
        connected: true,
        resolver: fake.call,
        kernelSelectedNodeId: (ExitPool pool) => 'n1',
        poolMembers: (ExitPool pool) => _nodes(),
      );
      expect(
        result.steps.map((DnsTraceStep s) => s.title).toList(),
        <String>[
          'DNS 规则与服务器',
          '实测解析 · 系统解析器（本机直连）',
          '实测解析 · 所选 DoH 服务器',
          'FakeIP 判定',
          '策略与最终出口',
        ],
      );
      expect(result.steps[0].evidence, DnsTraceEvidence.derived);
      expect(result.steps[0].detail, contains('dns-direct'));
      expect(result.steps[1].evidence, DnsTraceEvidence.measured);
      expect(result.steps[1].detail, contains('永不进 TUN'));
      expect(result.steps[1].detail, contains('直连基线'));
      expect(result.steps[2].detail, contains('直连查询 dns.alidns.com'));
      expect(result.steps[3].trailing, '真实 IP');
      expect(result.steps[4].detail, contains('出口池「默认池」'));
      expect(result.steps[4].detail, contains('当前节点：节点甲（内核上报'));
      final DnsMeasureRequest doh = fake.requests.firstWhere(
          (DnsMeasureRequest r) => r.kind == DnsMeasureKind.dohDirect);
      expect(doh.serverHost, 'dns.alidns.com');
    });

    test('FakeIP 链：系统实测拿到合成地址，DoH 步诚实标未知', () async {
      final _FakeResolver fake =
          _FakeResolver(<DnsMeasureKind, DnsMeasuredAnswer>{
        DnsMeasureKind.system: const DnsMeasuredAnswer(
          addresses: <String>['198.18.0.9'],
          ms: 3,
        ),
      });
      final DnsTraceResult result = await runDnsTrace(
        domain: 'example.com',
        config: _config(<Map<String, dynamic>>[
          <String, dynamic>{
            'query_type': <String>['A', 'AAAA'],
            'action': 'route',
            'server': 'dns-fake',
          },
        ]),
        profile: _profile(),
        nodes: _nodes(),
        connected: true,
        resolver: fake.call,
        poolMembers: (ExitPool pool) => _nodes(),
      );
      expect(result.dohAnswer, isNull);
      expect(fake.requests.length, 1); // 只查了系统解析器
      final DnsTraceStep dohStep = result.steps[2];
      expect(dohStep.evidence, DnsTraceEvidence.unknown);
      expect(dohStep.detail, contains('FakeIP 合成地址'));
      expect(result.steps[3].trailing, '含 FakeIP');
      expect(result.steps[3].detail, contains('198.18.0.9：FakeIP'));
      // 匹配模拟对 FakeIP 的诚实说明被带出来。
      expect(result.steps[4].detail, contains('FakeIP'));
    });

    test('解析失败与未连接远程 DoH：诚实显示，不冒充实测', () async {
      final _FakeResolver fake =
          _FakeResolver(<DnsMeasureKind, DnsMeasuredAnswer>{
        DnsMeasureKind.system: const DnsMeasuredAnswer(error: '解析超时'),
      });
      final DnsTraceResult result = await runDnsTrace(
        domain: 'example.com',
        config: _config(const <Map<String, dynamic>>[]),
        profile: _profile(),
        nodes: _nodes(),
        connected: false,
        resolver: fake.call,
        poolMembers: (ExitPool pool) => _nodes(),
      );
      expect(result.derivationA.serverTag, 'dns-remote');
      expect(result.steps[1].ok, isFalse);
      expect(result.steps[1].detail, contains('解析失败：解析超时'));
      expect(result.steps[1].detail, contains('未连接'));
      expect(result.steps[2].evidence, DnsTraceEvidence.unknown);
      expect(result.steps[2].detail, contains('未实测'));
      expect(result.steps[3].evidence, DnsTraceEvidence.unknown);
      expect(result.dohAnswer, isNull);
    });

    test('已连接远程 DoH 经混合入站指定池用户实测，失败诚实显示', () async {
      final _FakeResolver fake =
          _FakeResolver(<DnsMeasureKind, DnsMeasuredAnswer>{
        DnsMeasureKind.system: const DnsMeasuredAnswer(
          addresses: <String>['198.18.0.9'],
          ms: 3,
        ),
        DnsMeasureKind.dohViaMixed:
            const DnsMeasuredAnswer(error: 'A 查询超时；AAAA 查询超时'),
      });
      final DnsTraceResult result = await runDnsTrace(
        domain: 'example.com',
        config: _config(const <Map<String, dynamic>>[]),
        profile: _profile(),
        nodes: _nodes(),
        connected: true,
        resolver: fake.call,
        poolMembers: (ExitPool pool) => _nodes(),
      );
      final DnsMeasureRequest doh = fake.requests.firstWhere(
          (DnsMeasureRequest r) => r.kind == DnsMeasureKind.dohViaMixed);
      expect(doh.serverHost, 'dns.google');
      expect(doh.username, 'probe-p1');
      expect(doh.mixedPort, 7890);
      expect(result.steps[2].evidence, DnsTraceEvidence.measured);
      expect(result.steps[2].ok, isFalse);
      expect(result.steps[2].detail, contains('查询失败：A 查询超时'));
      expect(result.steps[2].detail, contains('指定池「默认池」用户'));
    });

    test('fallback 链：实测直连回包后推导改走直连 DoH 且复用同一次查询', () async {
      final _FakeResolver fake =
          _FakeResolver(<DnsMeasureKind, DnsMeasuredAnswer>{
        DnsMeasureKind.system: const DnsMeasuredAnswer(
          addresses: <String>['203.0.113.9'],
          ms: 9,
        ),
        DnsMeasureKind.dohDirect: const DnsMeasuredAnswer(
          addresses: <String>['203.0.113.9'],
          ms: 25,
        ),
      });
      final DnsTraceResult result = await runDnsTrace(
        domain: 'unlisted.example.net',
        config: _config(<Map<String, dynamic>>[
          <String, dynamic>{
            'query_type': <String>['A'],
            'action': 'evaluate',
            'server': 'dns-direct',
            'timeout': '2s',
          },
          <String, dynamic>{
            'match_response': true,
            'rule_set': <String>['geoip-cn'],
            'action': 'route',
            'server': 'dns-direct',
          },
          <String, dynamic>{
            'query_type': <String>['A'],
            'action': 'route',
            'server': 'dns-fake',
          },
        ]),
        profile: _profile(),
        nodes: _nodes(),
        connected: true,
        resolver: fake.call,
        rulesetMatcher: (RuleSetRef ref, {String? domain, String? ip}) async =>
            ip == '203.0.113.9'
                ? const DomainVerdict(RulesetVerdict.hit, '命中规则集 geoip-cn')
                : const DomainVerdict(RulesetVerdict.miss, ''),
        poolMembers: (ExitPool pool) => _nodes(),
      );
      expect(result.derivationA.serverTag, 'dns-direct');
      expect(result.derivationA.usedResponseIps, isTrue);
      expect(result.steps[0].detail, contains('实测直连回包'));
      // 直连 DoH 只查了一次（回包探测与所选服务器同一次）。
      expect(
        fake.requests
            .where((DnsMeasureRequest r) => r.kind == DnsMeasureKind.dohDirect)
            .length,
        1,
      );
      expect(result.steps[2].detail, contains('同一次查询'));
    });

    test('取消：抛 DnsTraceCancelled，不产出结果', () async {
      bool cancelled = false;
      final _FakeResolver fake =
          _FakeResolver(<DnsMeasureKind, DnsMeasuredAnswer>{
        DnsMeasureKind.system: const DnsMeasuredAnswer(
          addresses: <String>['203.0.113.7'],
        ),
      });
      await expectLater(
        runDnsTrace(
          domain: 'example.com',
          config: _config(const <Map<String, dynamic>>[]),
          profile: _profile(),
          nodes: _nodes(),
          connected: true,
          resolver: (DnsMeasureRequest r) async {
            cancelled = true;
            return fake.call(r);
          },
          isCancelled: () => cancelled,
        ),
        throwsA(isA<DnsTraceCancelled>()),
      );
    });

    test('english: 五步标题/详情/状态全英文，外部中文详情被映射', () async {
      final _FakeResolver fake =
          _FakeResolver(<DnsMeasureKind, DnsMeasuredAnswer>{
        DnsMeasureKind.system: const DnsMeasuredAnswer(
          addresses: <String>['203.0.113.7'],
          ms: 12,
        ),
        DnsMeasureKind.dohDirect: const DnsMeasuredAnswer(
          addresses: <String>['203.0.113.7'],
          cnames: <String>['cdn.example.cn'],
          ms: 30,
        ),
      });
      final DnsTraceResult result = await runDnsTrace(
        domain: 'www.example.cn',
        config: _config(<Map<String, dynamic>>[
          <String, dynamic>{
            'domain_suffix': <String>['example.cn'],
            'action': 'route',
            'server': 'dns-direct',
          },
        ]),
        profile: _profile(),
        nodes: _nodes(),
        connected: true,
        resolver: fake.call,
        kernelSelectedNodeId: (ExitPool pool) => 'n1',
        poolMembers: (ExitPool pool) => _nodes(),
        english: true,
      );
      expect(
        result.steps.map((DnsTraceStep s) => s.title).toList(),
        <String>[
          'DNS rules & server',
          'Measured · system resolver (direct from this device)',
          'Measured · selected DoH server',
          'FakeIP check',
          'Policy & final exit',
        ],
      );
      expect(result.steps[0].detail, contains('direct DoH'));
      expect(result.steps[0].detail, contains('Matched DNS rule #1'));
      expect(result.steps[0].detail, contains('suffix example.cn'));
      expect(result.steps[0].trailing, 'Definite');
      expect(result.steps[1].detail, contains('Path:'));
      expect(
          result.steps[2].detail, contains('queried dns.alidns.com directly'));
      expect(result.steps[3].trailing, 'Real IP');
      expect(result.steps[3].detail, contains('203.0.113.7: real address'));
      expect(result.steps[4].detail, contains('Exit pool'));
      expect(result.steps[4].detail, contains('Current node:'));
      expect(result.steps[4].trailing, 'Definite');
      expect(DnsTraceEvidence.measured.labelFor(true), 'Measured');
      expect(DnsTraceEvidence.derived.labelFor(true), 'Derived');
      expect(DnsTraceEvidence.unknown.labelFor(true), 'Unknown');
      // 关键中文残留不存在（池名「默认池」/节点名「节点甲」是
      // 用户数据，原样保留，不算界面文案残留）。
      final String all = result.steps
          .map((DnsTraceStep s) => '${s.title}\n${s.detail}\n${s.trailing}')
          .join('\n')
          .replaceAll('默认池', '')
          .replaceAll('节点甲', '');
      expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(all), isFalse, reason: all);
    });

    test('english: 失败与未实测原因也是英文', () async {
      final _FakeResolver fake =
          _FakeResolver(<DnsMeasureKind, DnsMeasuredAnswer>{
        DnsMeasureKind.system: const DnsMeasuredAnswer(error: '解析超时'),
      });
      final DnsTraceResult result = await runDnsTrace(
        domain: 'example.com',
        config: _config(const <Map<String, dynamic>>[]),
        profile: _profile(),
        nodes: _nodes(),
        connected: false,
        resolver: fake.call,
        poolMembers: (ExitPool pool) => _nodes(),
        english: true,
      );
      expect(result.steps[1].detail,
          contains('Resolution failed: resolution timed out'));
      expect(result.steps[1].detail, contains('not connected'));
      expect(result.steps[2].detail, contains('not measured'));
      expect(result.steps[3].detail, contains('No address was measured'));
      final String all = result.steps
          .map((DnsTraceStep s) => '${s.title}\n${s.detail}\n${s.trailing}')
          .join('\n')
          .replaceAll('默认池', '')
          .replaceAll('节点甲', '');
      expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(all), isFalse, reason: all);
    });
  });

  group('面板', () {
    Future<(AppController, EngineController)> pumpPanel(
      WidgetTester tester, {
      required DnsTraceResolver resolver,
      ValueChanged<String>? onOpenMatchSimulator,
      String language = SkyLanguage.zhHans,
    }) async {
      final AppController controller = AppController();
      final EngineController engine = EngineController(app: controller);
      addTearDown(() {
        engine.dispose();
        controller.dispose();
      });
      tester.view.physicalSize = const Size(640, 6000);
      tester.view.devicePixelRatio = 2.0; // 逻辑宽 320
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        SkyL10n(
          language: language,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(
                  size: const Size(320, 3000),
                  textScaler: const TextScaler.linear(2),
                ),
                child: SingleChildScrollView(
                  child: DnsTracePanel(
                    engine: engine,
                    controller: controller,
                    resolver: resolver,
                    onOpenMatchSimulator: onOpenMatchSimulator,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      return (controller, engine);
    }

    testWidgets('320px + 2x：用途说明常驻可见，展开三点齐全，跑完可跳链路追踪',
        (WidgetTester tester) async {
      String? openedDomain;
      await pumpPanel(
        tester,
        resolver: (DnsMeasureRequest r) async => const DnsMeasuredAnswer(
          addresses: <String>['203.0.113.7'],
          ms: 5,
        ),
        onOpenMatchSimulator: (String d) => openedDomain = d,
      );
      // 首次进入直接看到用途摘要。
      expect(find.text(kDnsTracePurposeSummary), findsOneWidget);
      await tester.tap(find.text('什么时候用、结果怎么看'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('这是干什么的'), findsOneWidget);
      expect(find.text('什么时候用它'), findsOneWidget);
      expect(find.text('结果怎么看'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.enterText(find.byType(TextField), 'example.com');
      await tester.tap(find.text('追踪解析链'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('DNS 规则与服务器'), findsOneWidget);
      expect(find.text('策略与最终出口'), findsOneWidget);
      expect(find.text('实测'), findsWidgets);
      expect(find.text('推导'), findsWidgets);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('在链路追踪中打开'));
      await tester.tap(find.text('在链路追踪中打开'));
      expect(openedDomain, 'example.com');
      expect(tester.takeException(), isNull);
    });

    testWidgets('可取消：查询挂起时点取消，结果丢弃并明示', (WidgetTester tester) async {
      final Completer<DnsMeasuredAnswer> gate = Completer<DnsMeasuredAnswer>();
      await pumpPanel(
        tester,
        resolver: (DnsMeasureRequest r) => gate.future,
      );
      await tester.enterText(find.byType(TextField), 'example.com');
      await tester.tap(find.text('追踪解析链'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('取消'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('已取消'), findsOneWidget);
      gate.complete(const DnsMeasuredAnswer(
        addresses: <String>['203.0.113.7'],
      ));
      await tester.pump(const Duration(milliseconds: 200));
      // 迟到的结果被丢弃，不覆盖取消状态。
      expect(find.text('DNS 规则与服务器'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('English: 用途三点/按钮/五步/状态全英文，无关键中文残留',
        (WidgetTester tester) async {
      String? openedDomain;
      await pumpPanel(
        tester,
        language: SkyLanguage.english,
        resolver: (DnsMeasureRequest r) async => const DnsMeasuredAnswer(
          addresses: <String>['203.0.113.7'],
          ms: 5,
        ),
        onOpenMatchSimulator: (String d) => openedDomain = d,
      );
      expect(find.text(kDnsTracePurposeSummaryEn), findsOneWidget);
      expect(find.text('Trace resolution chain'), findsOneWidget);
      expect(find.textContaining('Enter a domain and tap'), findsOneWidget);
      await tester.tap(find.text('When to use it & how to read it'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('What this does'), findsOneWidget);
      expect(find.text('When to use it'), findsOneWidget);
      expect(find.text('How to read the result'), findsOneWidget);
      expect(find.text('Hide explanation'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.enterText(find.byType(TextField), 'example.com');
      await tester.ensureVisible(find.text('Trace resolution chain'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Trace resolution chain'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('DNS rules & server'), findsOneWidget);
      expect(find.text('Measured · system resolver (direct from this device)'),
          findsOneWidget);
      expect(find.text('FakeIP check'), findsOneWidget);
      expect(find.text('Policy & final exit'), findsOneWidget);
      expect(find.text('Measured'), findsWidgets);
      expect(find.text('Derived'), findsWidgets);
      expect(
        find.byWidgetPredicate((Widget w) =>
            w is Text && (w.data == 'Definite' || w.data == 'Candidate')),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('Open in trace'));
      await tester.tap(find.text('Open in trace'));
      expect(openedDomain, 'example.com');

      // 关键中文残留不存在：扫全部 Text，池/节点等用户数据名
      // 若含中文不算界面文案，这里只断言已知界面词不出现。
      final String allText = tester
          .widgetList<Text>(find.byType(Text))
          .map((Text t) => t.data ?? '')
          .join('\n');
      for (final String zh in <String>[
        '这是干什么的',
        '什么时候用它',
        '结果怎么看',
        '追踪解析链',
        '追踪中',
        '取消',
        '实测',
        '推导',
        '未知',
        '确定',
        '候选',
        'DNS 规则与服务器',
        '策略与最终出口',
        '在链路追踪中打开',
        '请输入完整域名',
        '已取消',
      ]) {
        expect(allText.contains(zh), isFalse, reason: '残留中文「$zh」:\n$allText');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('English: 无效域名错误与取消状态为英文', (WidgetTester tester) async {
      final Completer<DnsMeasuredAnswer> gate = Completer<DnsMeasuredAnswer>();
      await pumpPanel(
        tester,
        language: SkyLanguage.english,
        resolver: (DnsMeasureRequest r) => gate.future,
      );
      await tester.enterText(find.byType(TextField), 'not a domain');
      await tester.tap(find.text('Trace resolution chain'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Enter a full domain, e.g. openai.com'), findsOneWidget);
      expect(find.textContaining('请输入'), findsNothing);

      await tester.enterText(find.byType(TextField), 'example.com');
      await tester.tap(find.text('Trace resolution chain'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Tracing…'), findsOneWidget);
      expect(find.textContaining('Deriving DNS rules'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Cancelled'), findsOneWidget);
      expect(find.textContaining('已取消'), findsNothing);
      gate.complete(const DnsMeasuredAnswer(
        addresses: <String>['203.0.113.7'],
      ));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('DNS rules & server'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
