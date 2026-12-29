/// Stop-bleed batch: mixed text rule-set AND/OR, pool-editor
/// save preservation, subscription sudden-drop guard, replace
/// import node-identity inheritance, HY2 port-list conversion,
/// DNS private rule order.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/custom_ruleset.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/subscription_service.dart';
import 'package:skylane/ui/widgets/pool_editor_sheet.dart';

import 'temp_dir_cleanup.dart';

class _FakeFetcher extends SubscriptionFetcher {
  _FakeFetcher(this.bodies);

  final List<String> bodies;
  int calls = 0;

  @override
  Future<FetchedSubscription> fetch(
    String url, {
    String? userAgent,
    ImportFormatChoice format = ImportFormatChoice.auto,
    String? proxy,
  }) async {
    final int call = calls++;
    final String body = bodies[call < bodies.length ? call : bodies.length - 1];
    return FetchedSubscription(body: body, effectiveFormat: format);
  }
}

String _links(int count, {String prefix = 'HK'}) => <String>[
      for (int i = 0; i < count; i++)
        'ss://YWVzLTI1Ni1nY206cGFzc3dvcmQ=@hk$i.example.com:8388#$prefix-$i',
    ].join('\n');

void main() {
  group('mixed text rule-set converts to OR rules', () {
    test('domain + ip + port fields become separate rules', () {
      const String text = 'DOMAIN-SUFFIX,example.com\n'
          'IP-CIDR,1.2.3.0/24\n'
          'DST-PORT,8443\n'
          'DOMAIN-KEYWORD,tracker\n';
      final RulesetInspection result = inspectRulesetBytes(utf8.encode(text));
      final Map<String, dynamic> stored =
          jsonDecode(utf8.decode(result.storedBytes)) as Map<String, dynamic>;
      final List<dynamic> rules = stored['rules'] as List<dynamic>;
      // No single rule may carry two matcher fields (AND trap).
      for (final dynamic rule in rules) {
        expect((rule as Map).length, 1, reason: '$rule');
      }
      final Map<String, dynamic> byField = <String, dynamic>{
        for (final dynamic rule in rules)
          (rule as Map).keys.single as String: rule.values.single,
      };
      expect(byField['domain_suffix'], <String>['example.com']);
      expect(byField['ip_cidr'], <String>['1.2.3.0/24']);
      expect(byField['port'], <int>[8443]);
      expect(byField['domain_keyword'], <String>['tracker']);
      expect(result.entryCount, 4);
    });
  });

  group('HY2 port lists', () {
    test('share link comma list becomes per-port ranges', () {
      final ProxyNode node = parseShareLink(
          'hysteria2://pw@hy.example.com:443,8443,9443?sni=hy.example.com#HY');
      expect(node.port, 443);
      expect(node.options['serverPorts'],
          <String>['443:443', '8443:8443', '9443:9443']);
    });

    test('share link mixed ranges stay separate', () {
      final ProxyNode node = parseShareLink(
          'hysteria2://pw@hy.example.com:20000-30000,40000-50000#HY');
      expect(
          node.options['serverPorts'], <String>['20000:30000', '40000:50000']);
    });

    test('mport query parameter is honoured', () {
      final ProxyNode node = parseShareLink(
          'hysteria2://pw@hy.example.com:443?mport=20000-30000,8443#HY');
      expect(node.options['serverPorts'], <String>['20000:30000', '8443:8443']);
    });

    test('clash ports list normalises single ports', () {
      final ParseResult parsed = parseSubscription('''
proxies:
  - name: HY
    type: hysteria2
    server: hy.example.com
    port: 443
    password: pw
    ports: 443,8443,20000-30000
''');
      expect(parsed.nodes.single.options['serverPorts'],
          <String>['443:443', '8443:8443', '20000:30000']);
    });

    test('compiler drops stored invalid multi-colon ranges', () {
      final ProxyNode node = ProxyNode(
        id: 'hy1',
        name: 'HY',
        protocol: ProxyProtocol.hysteria2,
        server: 'hy.example.com',
        port: 443,
        password: 'pw',
        options: const <String, dynamic>{
          'tls': true,
          'serverPorts': <String>['443:8443:9443'],
        },
      );
      final Map<String, dynamic> config =
          compileConfig(recommendedProfile(), <ProxyNode>[node]);
      final List<dynamic> outbounds = config['outbounds'] as List<dynamic>;
      final Map<String, dynamic> hy = outbounds
          .cast<Map<String, dynamic>>()
          .firstWhere((Map<String, dynamic> o) => o['type'] == 'hysteria2');
      expect(hy.containsKey('server_ports'), isFalse);
      expect(hy['server_port'], 443);
    });
  });

  group('DNS private rule order', () {
    test(
        'geosite-private routes to dns-local before ads/AAAA/fakeip, '
        'even with respect-rules off', () {
      for (final CompileOptions options in <CompileOptions>[
        const CompileOptions(),
        const CompileOptions(dnsRespectRules: false),
      ]) {
        final Map<String, dynamic> config = compileConfig(
          recommendedProfile(),
          <ProxyNode>[
            ProxyNode(
              id: 'n1',
              name: 'n1',
              protocol: ProxyProtocol.vless,
              server: 'n1.example.com',
              port: 443,
              uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
              options: const <String, dynamic>{'tls': true},
            ),
          ],
          options: options,
        );
        final List<Map<String, dynamic>> rules =
            ((config['dns'] as Map)['rules'] as List)
                .cast<Map<String, dynamic>>();
        final int privateIdx = rules.indexWhere((Map<String, dynamic> r) =>
            (r['rule_set'] as List?)
                ?.any((Object? t) => '$t'.contains('geosite-private')) ==
            true);
        expect(privateIdx, greaterThanOrEqualTo(0),
            reason: 'geosite-private rule missing: $rules');
        expect(rules[privateIdx]['server'], 'dns-local');
        // Before any reject (ads/AAAA) that is not the PTR guard,
        // and before FakeIP / dns-direct claims.
        for (int i = 0; i < rules.length; i++) {
          final Map<String, dynamic> r = rules[i];
          final bool isPtr =
              (r['query_type'] as List?)?.contains('PTR') == true;
          if (!isPtr &&
              (r['action'] == 'reject' ||
                  r['server'] == 'dns-fake' ||
                  r['server'] == 'dns-direct')) {
            expect(privateIdx, lessThan(i), reason: '$r');
          }
        }
        // geosite-cn must not be bundled into the private rule.
        expect(
          (rules[privateIdx]['rule_set'] as List)
              .any((Object? t) => '$t'.contains('geosite-cn')),
          isFalse,
        );
      }
    });
  });

  group('subscription sudden-drop guard + replace identity', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-bleed-');
    });

    tearDown(() async {
      await dir.deleteTemp();
    });

    test('update losing over half the nodes is refused, old kept', () async {
      final AppController c = AppController(
        store: AppStore(directory: dir),
        fetcher: _FakeFetcher(<String>[_links(2)]),
      );
      await c.load();
      c.commitUrlImport(
        url: 'https://example.com/sub',
        name: 'S',
        scope: ImportScopeNames.nodesOnly,
        fetched: const FetchedSubscription(body: ''),
        parsed: parseSubscription(_links(20)),
      );
      expect(c.subscriptions.single.nodes, hasLength(20));
      await expectLater(
        c.updateSubscription(
          c.subscriptions.single,
          scope: ImportScopeNames.nodesOnly,
        ),
        throwsA(isA<SubscriptionFetchException>().having(
            (SubscriptionFetchException e) => e.message,
            'message',
            contains('远少于'))),
      );
      expect(c.subscriptions.single.nodes, hasLength(20));
    });

    test('modest shrink still updates', () async {
      final AppController c = AppController(
        store: AppStore(directory: dir),
        fetcher: _FakeFetcher(<String>[_links(12)]),
      );
      await c.load();
      c.commitUrlImport(
        url: 'https://example.com/sub',
        name: 'S',
        scope: ImportScopeNames.nodesOnly,
        fetched: const FetchedSubscription(body: ''),
        parsed: parseSubscription(_links(20)),
      );
      final ImportReport report = await c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesOnly,
      );
      expect(report.nodeCount, 12);
    });

    test('replace import inherits node ids for renamed endpoints', () async {
      final AppController c = AppController(
        store: AppStore(directory: dir),
      );
      await c.load();
      c.commitUrlImport(
        url: 'https://example.com/sub',
        name: 'S',
        scope: ImportScopeNames.nodesOnly,
        fetched: const FetchedSubscription(body: ''),
        parsed: parseSubscription(_links(3)),
      );
      final String subId = c.subscriptions.single.id;
      final Map<String, String> before = <String, String>{
        for (final ProxyNode n in c.subscriptions.single.nodes) n.server: n.id,
      };
      // Same endpoints, every node renamed (parser ids move).
      c.commitUrlImport(
        url: 'https://example.com/sub2',
        name: 'S',
        scope: ImportScopeNames.nodesOnly,
        fetched: const FetchedSubscription(body: ''),
        parsed: parseSubscription(_links(3, prefix: '改名')),
        replaceSubscriptionId: subId,
      );
      expect(c.subscriptions, hasLength(1));
      for (final ProxyNode n in c.subscriptions.single.nodes) {
        expect(n.id, before[n.server], reason: n.name);
      }
    });
  });

  group('pool editor save preservation', () {
    testWidgets('unknown members, exclusions, pin and source survive',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      PoolEditorResult? result;
      final ExitPool existing = ExitPool(
        id: 'pool-1',
        name: '导入池',
        nodeIds: <String>['jp1', 'gone-node'],
        excludedNodeIds: <String>['gone-excluded'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'gone-node',
        sourceSubscriptionId: 'sub-42',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async {
                  result = await showPoolEditorSheet(
                    context,
                    nodes: const <PoolEditorNode>[
                      PoolEditorNode(
                        id: 'jp1',
                        name: 'JP 01',
                        regionCode: 'JP',
                        protocolLabel: 'VLESS',
                        sourceName: '订阅A',
                      ),
                    ],
                    existing: existing,
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final ExitPool pool = result!.pool!;
      expect(pool.nodeIds.toSet(), <String>{'jp1', 'gone-node'});
      expect(pool.excludedNodeIds, <String>['gone-excluded']);
      expect(pool.selectedNodeId, 'gone-node');
      expect(pool.sourceSubscriptionId, 'sub-42');
    });

    test('failover/load-balance descriptions are honest about urltest', () {
      final Map<SelectorType, String> hints = <SelectorType, String>{
        for (final (SelectorType, String, String) m in poolSelectorModes)
          m.$1: m.$3,
      };
      expect(hints[SelectorType.failover], contains('urltest 近似'));
      expect(hints[SelectorType.failover], isNot(contains('优先第一个')));
      expect(hints[SelectorType.loadBalance], contains('不分摊连接'));
    });
  });
}
