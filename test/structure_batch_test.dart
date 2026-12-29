/// Structure-batch regressions: unused/broken node pruning and
/// isolation, interrupt_exist_connections option, stable imported
/// policy ids, ruleset stamp/content binding, and the engine's
/// live selectOutbound switch with hot-reload fallback.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/ruleset_updater.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'temp_dir_cleanup.dart';

ProxyNode _node(String id, {String? uuid}) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: uuid ?? 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

RoutingProfile _profile(List<ExitPool> pools, {String? finalPoolId}) =>
    RoutingProfile(
      id: 'p',
      name: 'p',
      pools: pools,
      policies: const <FlowPolicy>[],
      finalPoolId: finalPoolId ?? pools.first.id,
    );

List<String> _outboundTags(Map<String, dynamic> config) =>
    (config['outbounds'] as List)
        .cast<Map<String, dynamic>>()
        .map((o) => o['tag'] as String)
        .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('unused / broken node pruning', () {
    test('unreferenced broken node is pruned with warning, no error', () {
      final profile = _profile(<ExitPool>[
        ExitPool(id: 'good', name: 'Good', nodeIds: <String>['n1']),
      ]);
      final nodes = <ProxyNode>[_node('n1'), _node('bad', uuid: '')];
      final result = compileConfigWithWarnings(profile, nodes);
      expect(_outboundTags(result.config), isNot(contains('bad')));
      expect(result.warnings.map((w) => w.code),
          contains('node_unused_invalid_pruned'));
      final issues = validateCompileInputs(profile, nodes);
      expect(issues.where((i) => i.isError), isEmpty);
    });

    test('unreferenced healthy node is pruned too (config size)', () {
      final profile = _profile(<ExitPool>[
        ExitPool(id: 'good', name: 'Good', nodeIds: <String>['n1']),
      ]);
      final nodes = <ProxyNode>[_node('n1'), _node('spare')];
      final config = compileConfig(profile, nodes);
      expect(_outboundTags(config), isNot(contains('spare')));
      expect(compileTags(profile, nodes).nodeTags, isNot(contains('spare')));
    });

    test('broken pool member isolated, healthy member keeps pool up', () {
      final profile = _profile(<ExitPool>[
        ExitPool(
          id: 'auto',
          name: 'Auto',
          nodeIds: <String>['n1', 'bad'],
          selectorType: SelectorType.auto,
        ),
      ]);
      final nodes = <ProxyNode>[_node('n1'), _node('bad', uuid: 'junk')];
      final result = compileConfigWithWarnings(profile, nodes);
      expect(_outboundTags(result.config), isNot(contains('bad')));
      expect(result.warnings.map((w) => w.code),
          contains('node_isolated_invalid'));
      final issues = validateCompileInputs(profile, nodes);
      expect(issues.where((i) => i.isError), isEmpty);
    });

    test('manually pinned broken node still errors', () {
      final profile = _profile(<ExitPool>[
        ExitPool(
          id: 'manual',
          name: 'Manual',
          nodeIds: <String>['n1', 'bad'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'bad',
        ),
      ]);
      final nodes = <ProxyNode>[_node('n1'), _node('bad', uuid: '')];
      final issues = validateCompileInputs(profile, nodes);
      expect(issues.where((i) => i.isError).map((i) => i.code),
          contains('node_uuid_empty'));
    });

    test('pool of only broken members errors instead of emptying', () {
      final profile = _profile(<ExitPool>[
        ExitPool(
          id: 'auto',
          name: 'Auto',
          nodeIds: <String>['bad'],
          selectorType: SelectorType.auto,
        ),
      ]);
      final nodes = <ProxyNode>[_node('bad', uuid: '')];
      final issues = validateCompileInputs(profile, nodes);
      expect(issues.where((i) => i.isError), isNotEmpty);
    });

    test('detour front kept; compileTags agrees with compiled tags', () {
      final profile = _profile(<ExitPool>[
        ExitPool(id: 'good', name: 'Good', nodeIds: <String>['n1']),
      ]);
      final nodes = <ProxyNode>[_node('n1'), _node('front')];
      const detours = <String, String>{'n1': 'front'};
      final config = compileConfig(profile, nodes, detourByNodeId: detours);
      expect(_outboundTags(config), contains('front'));
      final tags = compileTags(profile, nodes, detourByNodeId: detours);
      expect(tags.nodeTags['front'], 'front');
      expect(tags.nodeTags['n1'], 'n1');
    });
  });

  group('interrupt_exist_connections', () {
    RoutingProfile profile() => _profile(<ExitPool>[
          ExitPool(
            id: 'auto',
            name: 'Auto',
            nodeIds: <String>['n1', 'n2'],
            selectorType: SelectorType.auto,
          ),
          ExitPool(
            id: 'manual',
            name: 'Manual',
            nodeIds: <String>['n1'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'n1',
          ),
        ], finalPoolId: 'auto');
    final nodes = <ProxyNode>[_node('n1'), _node('n2')];

    test('off by default, on when the option is set', () {
      for (final (options, expected) in <(CompileOptions, bool)>[
        (const CompileOptions(), false),
        (const CompileOptions(interruptExistConnections: true), true),
      ]) {
        final config = compileConfig(profile(), nodes, options: options);
        final groups = (config['outbounds'] as List)
            .cast<Map<String, dynamic>>()
            .where((o) => o.containsKey('interrupt_exist_connections'));
        expect(groups, isNotEmpty);
        for (final g in groups) {
          expect(g['interrupt_exist_connections'], expected,
              reason: 'group ${g['tag']}');
        }
      }
    });

    test('AppSettings round-trips, old JSON defaults off', () {
      final on = AppSettings(interruptExistConnections: true);
      expect(
          AppSettings.fromJson(on.toJson()).interruptExistConnections, isTrue);
      final old = on.toJson()..remove('interruptExistConnections');
      expect(AppSettings.fromJson(old).interruptExistConnections, isFalse);
    });
  });

  group('stable imported policy ids', () {
    String clash(List<String> rules) => '''
proxies:
  - name: HK 01
    type: ss
    server: hk.example.com
    port: 8388
    cipher: aes-256-gcm
    password: pw
proxy-groups:
  - name: Proxy
    type: select
    proxies: [HK 01, DIRECT]
rules:
${rules.map((r) => '  - $r').join('\n')}
''';

    Map<String, String> policyIds(String yaml) {
      final outcome = applyImportMode(
        parseSubscription(yaml),
        ImportMode.nodesAndPolicies,
      );
      return <String, String>{
        for (final p in outcome.profile.policies)
          p.flowClass.domainSuffixes.join(','): p.id,
      };
    }

    test('inserting a rule above keeps existing policy ids', () {
      final before = policyIds(clash(<String>[
        'DOMAIN-SUFFIX,example.com,Proxy',
        'DOMAIN-SUFFIX,other.com,DIRECT',
        'MATCH,Proxy',
      ]));
      final after = policyIds(clash(<String>[
        'DOMAIN-SUFFIX,new.com,DIRECT',
        'DOMAIN-SUFFIX,example.com,Proxy',
        'DOMAIN-SUFFIX,other.com,DIRECT',
        'MATCH,Proxy',
      ]));
      expect(after['example.com'], before['example.com']);
      expect(after['other.com'], before['other.com']);
      expect(before['example.com'], startsWith('imported-policy-'));
    });

    test('duplicate rules get unique ids', () {
      final outcome = applyImportMode(
        parseSubscription(clash(<String>[
          'DOMAIN-SUFFIX,example.com,Proxy',
          'DOMAIN-SUFFIX,example.com,Proxy',
          'MATCH,Proxy',
        ])),
        ImportMode.nodesAndPolicies,
      );
      final ids = outcome.profile.policies.map((p) => p.id).toList();
      expect(ids.toSet(), hasLength(ids.length));
    });

    test('sing-box rules keep ids when reordered', () {
      String singBox(List<Map<String, dynamic>> rules) =>
          jsonEncode(<String, dynamic>{
            'outbounds': <Map<String, dynamic>>[
              <String, dynamic>{
                'type': 'trojan',
                'tag': 'HK 01',
                'server': 'hk.example.com',
                'server_port': 443,
                'password': 'pw',
              },
              <String, dynamic>{
                'type': 'selector',
                'tag': 'Proxy',
                'outbounds': <String>['HK 01', 'direct'],
              },
              <String, dynamic>{'type': 'direct', 'tag': 'direct'},
            ],
            'route': <String, dynamic>{
              'rules': rules,
              'final': 'Proxy',
            },
          });
      Map<String, String> ids(String json) {
        final outcome = applyImportMode(
          parseSubscription(json),
          ImportMode.nodesAndPolicies,
        );
        return <String, String>{
          for (final p in outcome.profile.policies)
            p.flowClass.domainSuffixes.join(','): p.id,
        };
      }

      final ruleA = <String, dynamic>{
        'domain_suffix': <String>['example.com'],
        'outbound': 'Proxy',
      };
      final ruleB = <String, dynamic>{
        'domain_suffix': <String>['other.com'],
        'outbound': 'direct',
      };
      final before = ids(singBox(<Map<String, dynamic>>[ruleA, ruleB]));
      final after = ids(singBox(<Map<String, dynamic>>[
        <String, dynamic>{
          'domain_suffix': <String>['new.com'],
          'outbound': 'direct',
        },
        ruleA,
        ruleB,
      ]));
      expect(after['example.com'], before['example.com']);
      expect(after['other.com'], before['other.com']);
    });
  });

  group('ruleset stamp / content binding', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane_structure_rs');
    });
    tearDown(() async {
      await dir.deleteTemp();
    });

    List<int> sourceBytes(String domain) => utf8.encode(jsonEncode(
          <String, dynamic>{
            'version': 1,
            'rules': <Map<String, dynamic>>[
              <String, dynamic>{
                'domain_suffix': <String>[domain],
              },
            ],
          },
        ));

    test('contentHash JSON round-trip; clearCache and URL change', () {
      const ref = RuleSetRef(
        tag: 'geosite-x',
        url: 'https://example.com/x.json',
        format: 'source',
        path: '/cache/geosite-x.json',
        version: 'etag-1',
        contentHash: 'abc123',
      );
      final restored = RuleSetRef.fromJson(ref.toJson());
      expect(restored.contentHash, 'abc123');
      expect(restored.version, 'etag-1');

      final cleared = ref.copyWith(clearCache: true);
      expect(cleared.contentHash, isNull);
      expect(cleared.version, isNull);
      expect(cleared.path, isNull);

      // URL change drops the upstream stamp (it described the old
      // source) but keeps the local content hash.
      final moved = ref.copyWith(url: 'https://mirror.example.com/x.json');
      expect(moved.version, isNull);
      expect(moved.contentHash, 'abc123');
    });

    test('atomicReplace binds hash and clears stale stamp', () async {
      final updater = LocalRulesetUpdater(directoryPath: dir.path);
      final bytes = sourceBytes('example.com');
      final stored = await updater.atomicReplace(
        const RuleSetRef(
          tag: 'geosite-x',
          url: 'https://example.com/x.json',
          format: 'source',
          version: 'etag-of-other-content',
        ),
        bytes,
      );
      expect(stored.contentHash, sha256.convert(bytes).toString());
      expect(stored.version, isNull,
          reason: 'no stamp supplied: old stamp must not describe '
              'the new bytes');

      final stamped = await updater.atomicReplace(
        stored,
        sourceBytes('other.com'),
        version: 'etag-2',
      );
      expect(stamped.version, 'etag-2');
      expect(stamped.contentHash,
          sha256.convert(sourceBytes('other.com')).toString());
    });

    test('checkCached detects same-path content replacement', () async {
      final updater = LocalRulesetUpdater(directoryPath: dir.path);
      final stored = await updater.atomicReplace(
        const RuleSetRef(
          tag: 'geosite-x',
          url: 'https://example.com/x.json',
          format: 'source',
        ),
        sourceBytes('example.com'),
      );
      expect((await updater.checkCached(stored)).health, RulesetCacheHealth.ok);
      // Valid JSON, wrong content (sync mix-up / tamper): the
      // parse check alone would pass this.
      await File(stored.path!).writeAsBytes(sourceBytes('evil.com'));
      expect((await updater.checkCached(stored)).health,
          RulesetCacheHealth.corrupt);
    });
  });

  group('live selectOutbound switch', () {
    const channel = MethodChannel('com.skylane.app/kernel');
    late List<MethodCall> calls;
    late bool selectResult;

    setUp(() {
      calls = <MethodCall>[];
      selectResult = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'selectOutbound' => selectResult,
          'start' => true,
          'stop' => true,
          'prepareVpn' => true,
          _ => null,
        };
      });
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    EngineController runningEngine() {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setNodes(<ProxyNode>[_node('n1'), _node('n2')]);
      engine.setProfile(_profile(<ExitPool>[
        ExitPool(
          id: 'manual',
          name: 'Manual',
          nodeIds: <String>['n1', 'n2'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'n1',
        ),
      ]));
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      return engine;
    }

    test('manual -> manual switches live, no config reload', () async {
      final engine = runningEngine();
      engine.setPoolSelector('manual',
          selectorType: SelectorType.manual, selectedNodeId: 'n2');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final selects = calls.where((c) => c.method == 'selectOutbound').toList();
      expect(selects, hasLength(1));
      final args = selects.single.arguments as Map;
      expect(args['groupTag'], 'Manual');
      expect(args['outboundTag'], 'n2');
      expect(calls.where((c) => c.method == 'start'), isEmpty,
          reason: 'live switch must not hot-reload the config');
    });

    test('live switch failure falls back to hot reload', () async {
      selectResult = false;
      final engine = runningEngine();
      engine.setPoolSelector('manual',
          selectorType: SelectorType.manual, selectedNodeId: 'n2');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(calls.where((c) => c.method == 'selectOutbound'), hasLength(1));
      expect(calls.where((c) => c.method == 'start'), isNotEmpty,
          reason: 'failed live switch must reload so the kernel '
              'matches the persisted selection');
    });
  });
}
