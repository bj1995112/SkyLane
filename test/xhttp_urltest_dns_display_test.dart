/// xhttp exclusion, urltest fake-timeout fix, DNS effective-state
/// labelling: xhttp nodes never enter pools/config, manual/chain
/// pools are not urltest-swept, DNS switches report inert states.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/subscription_service.dart';
import 'temp_dir_cleanup.dart';

ProxyNode _node(String id, {String? transport}) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: <String, dynamic>{
        'tls': true,
        if (transport != null) 'transportType': transport,
        if (transport == 'ws') 'wsPath': '/ws',
        if (transport == 'xhttp') 'xhttpPath': '/x',
      },
    );

RoutingProfile _profile({
  List<ExitPool>? pools,
  List<RuleSetRef>? ruleSets,
  bool finalDirect = false,
  String? finalPoolId,
}) {
  final List<ExitPool> effectivePools = pools ??
      <ExitPool>[
        ExitPool(
          id: 'proxy',
          name: 'Proxy',
          nodeIds: const <String>['ws1', 'xh1'],
        ),
      ];
  return RoutingProfile(
    id: 'p',
    name: 'p',
    pools: effectivePools,
    // Every pool referenced: unreferenced shared pools are
    // 未被使用 residue and do not compile.
    policies: <FlowPolicy>[
      for (final ExitPool pool in effectivePools)
        FlowPolicy(
          id: 'rule-${pool.id}',
          name: 'rule-${pool.id}',
          flowClass: FlowClass(
            id: 'c-${pool.id}',
            name: 'c-${pool.id}',
            domainSuffixes: <String>['${pool.id}.example'],
          ),
          poolId: pool.id,
          sharedExit: true,
        ),
    ],
    ruleSets: ruleSets,
    finalDirect: finalDirect,
    finalPoolId: finalPoolId,
  );
}

List<Map<String, dynamic>> _outbounds(CompileResult r) =>
    (r.config['outbounds'] as List).cast<Map<String, dynamic>>();

void main() {
  group('xhttp exclusion', () {
    test('xhttp node gets no outbound and no pool membership', () {
      final CompileResult r = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('ws1', transport: 'ws'),
          _node('xh1', transport: 'xhttp')
        ],
      );
      final List<String> tags =
          _outbounds(r).map((Map<String, dynamic> o) => '${o['tag']}').toList();
      expect(tags, contains('ws1'));
      expect(tags, isNot(contains('xh1')));
      final Map<String, dynamic> pool = _outbounds(r)
          .firstWhere((Map<String, dynamic> o) => o['tag'] == 'Proxy');
      expect(pool['outbounds'], <String>['ws1']);
      expect(r.warnings.map((CompileIssue w) => w.code),
          contains('node_xhttp_unsupported'));
      expect(
        compileTags(
                _profile(), <ProxyNode>[_node('xh1', transport: 'splithttp')])
            .nodeTags,
        isEmpty,
      );
    });

    test('all-xhttp pool fails closed instead of bare-TCP exit', () {
      final CompileResult r = compileConfigWithWarnings(
        _profile(pools: <ExitPool>[
          ExitPool(id: 'proxy', name: 'Proxy', includeAll: true),
        ], finalPoolId: 'proxy'),
        <ProxyNode>[_node('xh1', transport: 'xhttp')],
      );
      expect(r.warnings.map((CompileIssue w) => w.code),
          containsAll(<String>['node_xhttp_unsupported', 'empty_exit_pool']));
      // Foreign DNS refused, not resolved direct.
      final Map<String, dynamic> dns = r.config['dns'] as Map<String, dynamic>;
      final List<dynamic> rules = dns['rules'] as List<dynamic>;
      expect((rules.last as Map)['action'], 'reject');
    });

    test('isUsableExit / isXhttpNode classification', () {
      expect(_node('a', transport: 'xhttp').isUsableExit, isFalse);
      expect(_node('a', transport: 'XHTTP').isXhttpNode, isTrue);
      expect(_node('a', transport: 'ws').isUsableExit, isTrue);
      expect(_node('a').isUsableExit, isTrue);
    });
  });

  group('urltestPoolIds', () {
    test('only real urltest pools are swept', () {
      final List<ProxyNode> nodes = <ProxyNode>[
        _node('ws1', transport: 'ws'),
        _node('xh1', transport: 'xhttp'),
      ];
      final RoutingProfile profile = _profile(pools: <ExitPool>[
        ExitPool(id: 'auto', name: 'Auto', nodeIds: const <String>['ws1']),
        ExitPool(
          id: 'smart',
          name: 'Smart',
          nodeIds: const <String>['ws1'],
          selectorType: SelectorType.smart,
        ),
        ExitPool(
          id: 'manual',
          name: 'Manual',
          nodeIds: const <String>['ws1'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'ws1',
        ),
        ExitPool(
          id: 'chain',
          name: 'Chain',
          nodeIds: const <String>['ws1'],
          chainNodeIds: const <String>['ws1'],
        ),
        ExitPool(id: 'empty', name: 'Empty'),
        ExitPool(id: 'xonly', name: 'XOnly', nodeIds: const <String>['xh1']),
        ExitPool(
          id: 'excluded',
          name: 'Excluded',
          nodeIds: const <String>['ws1'],
          excludedNodeIds: const <String>['ws1'],
        ),
      ]);
      expect(urltestPoolIds(profile, nodes), <String>{'auto', 'smart'});
    });
  });

  group('dnsEffectiveState', () {
    const List<RuleSetRef> fullSets = <RuleSetRef>[
      RuleSetRef(tag: 'geosite-cn', url: 'https://example.com/a.srs'),
      RuleSetRef(tag: 'geoip-cn', url: 'https://example.com/b.srs'),
    ];

    test('all conditions met: respect + fallback effective', () {
      final s = dnsEffectiveState(
        _profile(ruleSets: fullSets, finalPoolId: 'proxy'),
        <ProxyNode>[_node('ws1', transport: 'ws')],
        respectRules: true,
        fallbackFilter: true,
        ipv6Mode: 'tunnel',
      );
      expect(s.respectRulesEffective, isTrue);
      expect(s.fallbackEffective, isTrue);
      expect(s.fallbackBlockedReason, isNull);
      expect(s.remoteDirect, isFalse);
      expect(s.remoteRejected, isFalse);
    });

    test('missing geoip-cn: fallback inert with reason', () {
      final s = dnsEffectiveState(
        _profile(
          ruleSets: const <RuleSetRef>[
            RuleSetRef(tag: 'geosite-cn', url: 'https://example.com/a.srs'),
          ],
          finalPoolId: 'proxy',
        ),
        <ProxyNode>[_node('ws1', transport: 'ws')],
        respectRules: true,
        fallbackFilter: true,
        ipv6Mode: 'tunnel',
      );
      expect(s.fallbackEffective, isFalse);
      expect(s.fallbackBlockedReason, contains('geoip-cn'));
    });

    test('no direct tags: respect inert; respect off blocks fallback', () {
      final RoutingProfile p = _profile(finalPoolId: 'proxy');
      final List<ProxyNode> nodes = <ProxyNode>[_node('ws1', transport: 'ws')];
      final a = dnsEffectiveState(p, nodes,
          respectRules: true, fallbackFilter: false, ipv6Mode: 'tunnel');
      expect(a.respectRulesEffective, isFalse);
      final b = dnsEffectiveState(
          _profile(ruleSets: fullSets, finalPoolId: 'proxy'), nodes,
          respectRules: false, fallbackFilter: true, ipv6Mode: 'tunnel');
      expect(b.fallbackEffective, isFalse);
      expect(b.fallbackBlockedReason, contains('遵循路由规则'));
    });

    test('final-direct: remote direct, fallback blocked', () {
      final s = dnsEffectiveState(
        _profile(ruleSets: fullSets, finalDirect: true),
        <ProxyNode>[_node('ws1', transport: 'ws')],
        respectRules: true,
        fallbackFilter: true,
        ipv6Mode: 'tunnel',
      );
      expect(s.remoteDirect, isTrue);
      expect(s.fallbackEffective, isFalse);
      expect(s.fallbackBlockedReason, contains('直连'));
    });

    test('empty final pool (all xhttp): remote rejected', () {
      final s = dnsEffectiveState(
        _profile(ruleSets: fullSets, finalPoolId: 'proxy'),
        <ProxyNode>[_node('xh1', transport: 'xhttp')],
        respectRules: true,
        fallbackFilter: true,
        ipv6Mode: 'tunnel',
      );
      expect(s.remoteRejected, isTrue);
      expect(s.fallbackEffective, isFalse);
    });

    test('ipv6 block forces ipv4_only strategy', () {
      final s = dnsEffectiveState(
        _profile(ruleSets: fullSets, finalPoolId: 'proxy'),
        <ProxyNode>[_node('ws1', transport: 'ws')],
        respectRules: true,
        fallbackFilter: false,
        ipv6Mode: 'block',
      );
      expect(s.effectiveStrategy, 'ipv4_only');
    });
  });

  group('all-xhttp subscription retries other UA', () {
    late Directory dir;
    late HttpServer server;
    late String subUrl;
    final List<String> seenUserAgents = <String>[];

    const String xhttpClash = '''
proxies:
  - name: XH 01
    type: vless
    server: xh.example.com
    port: 443
    uuid: bf000d23-0752-40b4-affe-68f7707a9661
    tls: true
    network: xhttp
    xhttp-opts:
      path: /x
''';
    const String wsSingBox = '{"outbounds":[{"type":"vless","tag":"WS 01",'
        '"server":"ws.example.com","server_port":443,'
        '"uuid":"bf000d23-0752-40b4-affe-68f7707a9661",'
        '"tls":{"enabled":true},'
        '"transport":{"type":"ws","path":"/ws"}}]}';

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-xhttp-');
      seenUserAgents.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      subUrl = 'http://127.0.0.1:${server.port}/sub';
      server.listen((HttpRequest request) {
        final String ua =
            request.headers.value(HttpHeaders.userAgentHeader) ?? '';
        seenUserAgents.add(ua);
        request.response
            .write(ua.contains('sing-box') ? wsSingBox : xhttpClash);
        request.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await dir.deleteTemp();
    });

    test('clash UA all-xhttp falls back to sing-box UA with usable node',
        () async {
      final AppController c = AppController(
        store: AppStore(directory: dir),
        fetcher: SubscriptionFetcher(timeout: const Duration(seconds: 5)),
      );
      await c.load();
      final (FetchedSubscription fetched, ParseResult parsed) =
          await c.previewUrl(subUrl);
      expect(seenUserAgents, hasLength(2));
      expect(parsed.nodes.single.name, 'WS 01');
      expect(parsed.nodes.single.isUsableExit, isTrue);
      expect(fetched.effectiveFormat, ImportFormatChoice.singBoxJson);
    });
  });
}
