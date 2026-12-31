/// Lane3b: pool identity uniqueness (editor block, write-path
/// guard, compiler refusal, load de-duplication), fallback-pool
/// self-heal for stored documents an imported `Proxy` group
/// overwrote, and Clash `Proxy` group import never replacing
/// the catch-all pool.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/widgets/pool_editor_sheet.dart';

import 'temp_dir_cleanup.dart';

ProxyNode _node(int i) => ProxyNode(
      id: 'n$i',
      name: '节点 $i',
      protocol: ProxyProtocol.trojan,
      server: 's$i.example.com',
      port: 443,
      password: 'pw',
      region: i.isEven ? 'HK' : 'JP',
    );

List<ProxyNode> _nodes(int count) =>
    <ProxyNode>[for (int i = 0; i < count; i++) _node(i)];

/// The corrupted stored profile: the catch-all holds an
/// imported 12-node manual select group, source-marked.
RoutingProfile _corruptProfile() => RoutingProfile(
      id: 'profile-1',
      name: '日常',
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'policy-1',
          name: '境外',
          flowClass: FlowClass(
            id: 'class-1',
            name: '境外',
            domainSuffixes: const <String>['example.com'],
          ),
          poolId: 'pool-proxy',
        ),
      ],
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-proxy',
          name: 'Proxy',
          nodeIds: <String>[for (int i = 0; i < 12; i++) 'n$i'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'n3',
          sourceSubscriptionId: 'sub-1',
        ),
        ExitPool(id: 'pool-ai', name: 'AI池', includeAll: true),
      ],
      finalPoolId: 'pool-proxy',
    );

int _ungroupedCount(RoutingProfile profile, List<ProxyNode> nodes) {
  bool grouped(ProxyNode node) => profile.pools.any(
        (ExitPool pool) =>
            !pool.excludedNodeIds.contains(node.id) &&
            (pool.nodeIds.contains(node.id) || poolDynamicMatches(pool, node)),
      );
  return nodes.where((ProxyNode n) => !grouped(n)).length;
}

void main() {
  group('pool name conflict (editor block)', () {
    test('built-in names are reserved for other pools', () {
      expect(poolNameConflict('Proxy'), contains('内置'));
      expect(poolNameConflict(' proxy '), contains('内置'));
      expect(poolNameConflict('AI池'), contains('内置'));
      expect(poolNameConflict('流媒体池', poolId: 'pool-ai'), contains('内置'));
      // The built-in pool itself may keep its own name.
      expect(poolNameConflict('Proxy', poolId: 'pool-proxy'), isNull);
      expect(poolNameConflict('AI池', poolId: 'pool-ai'), isNull);
    });

    test('duplicate of an existing pool name conflicts', () {
      expect(
        poolNameConflict('日本池', otherPoolNames: const <String>['日本池']),
        contains('同名'),
      );
      expect(
        poolNameConflict('日本池 2', otherPoolNames: const <String>['日本池']),
        isNull,
      );
    });

    testWidgets('editor refuses to save a duplicate / built-in name',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(780, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      PoolEditorResult? result;
      bool opened = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async {
                  opened = true;
                  result = await showPoolEditorSheet(
                    context,
                    nodes: const <PoolEditorNode>[
                      PoolEditorNode(
                        id: 'a',
                        name: '香港 01',
                        regionCode: 'HK',
                        protocolLabel: 'Trojan',
                        sourceName: '机场',
                        sourceId: 'sub1',
                        protocolWire: 'trojan',
                      ),
                    ],
                    initialName: 'Proxy',
                    initialPickedIds: const <String>{'a'},
                    otherPoolNames: const <String>['日本池'],
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(opened, isTrue);
      // Built-in name: conflict shown, save blocked, sheet stays.
      expect(find.textContaining('内置出口池的名称'), findsWidgets);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      expect(find.byKey(const ValueKey<String>('pool-editor-name')),
          findsOneWidget);
      // Existing pool name: also blocked.
      await tester.enterText(
        find.byKey(const ValueKey<String>('pool-editor-name')),
        '日本池',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('已有同名出口池'), findsWidgets);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      // A free name saves.
      await tester.enterText(
        find.byKey(const ValueKey<String>('pool-editor-name')),
        '香港池',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(result?.pool?.name, '香港池');
    });
  });

  group('write-path identity guard', () {
    test('upsert rejects duplicate name and duplicate id', () {
      final List<ExitPool> existing = <ExitPool>[
        ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true),
        ExitPool(id: 'pool-jp', name: '日本池'),
      ];
      expect(
        () => assertPoolUpsertValid(
          existing,
          ExitPool(id: 'pool-new', name: '日本池'),
        ),
        throwsStateError,
      );
      expect(
        () => assertPoolIdentitiesValid(<ExitPool>[
          ...existing,
          ExitPool(id: 'pool-jp', name: '大阪池'),
        ]),
        throwsStateError,
      );
    });

    test('built-in pool may not carry a source marker', () {
      expect(
        () => assertPoolUpsertValid(
          const <ExitPool>[],
          ExitPool(
            id: 'pool-proxy',
            name: 'Proxy',
            includeAll: true,
            sourceSubscriptionId: 'sub-1',
          ),
        ),
        throwsStateError,
      );
      // A user pool with a source marker is the normal import case.
      assertPoolUpsertValid(
        const <ExitPool>[],
        ExitPool(
          id: 'pool-imported',
          name: 'Proxy 2',
          sourceSubscriptionId: 'sub-1',
        ),
      );
    });
  });

  group('compiler duplicate pool id', () {
    final RoutingProfile dup = RoutingProfile(
      id: 'p',
      name: '重复',
      pools: <ExitPool>[
        ExitPool(id: 'pool-x', name: '甲池', includeAll: true),
        ExitPool(id: 'pool-x', name: '乙池', includeAll: true),
      ],
      finalPoolId: 'pool-x',
    );

    test('validate reports an error, compile refuses', () {
      final List<CompileIssue> issues = validateCompileInputs(dup, _nodes(3));
      expect(
        issues.any(
            (CompileIssue i) => i.isError && i.code == 'pool_id_duplicate'),
        isTrue,
      );
      expect(() => compileConfig(dup, _nodes(3)), throwsStateError);
      expect(() => compileTags(dup, _nodes(3)), throwsStateError);
    });
  });

  group('RoutingProfile.fromJson pool-id de-duplication', () {
    test('later duplicate is re-keyed and reported', () {
      final RoutingProfile profile = RoutingProfile.fromJson(<String, dynamic>{
        'id': 'p1',
        'name': '旧档',
        'pools': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'pool-proxy',
            'name': 'Proxy',
            'includeAll': true,
          },
          <String, dynamic>{
            'id': 'pool-proxy',
            'name': 'Proxy',
            'nodeIds': <String>['n0'],
          },
          <String, dynamic>{'id': '', 'name': '无 id 池'},
        ],
        'finalPoolId': 'pool-proxy',
      });
      expect(profile.pools.map((ExitPool p) => p.id).toSet(), hasLength(3));
      expect(profile.pools.first.id, 'pool-proxy');
      expect(profile.pools[1].id, 'pool-proxy-dup2');
      expect(profile.finalPoolId, 'pool-proxy');
      expect(profile.loadPoolIdRepairs, hasLength(2));
      expect(profile.loadPoolIdRepairs.join(), contains('pool-proxy-dup2'));
    });

    test('old JSON without new fields still loads', () {
      final RoutingProfile profile = RoutingProfile.fromJson(<String, dynamic>{
        'id': 'old',
        'name': '老版本',
        'pools': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'pool-proxy',
            'name': 'Proxy',
            'nodeIds': <String>[],
            'regionFilter': <String>['HK'],
            'includeAll': false,
            'selectorType': 'auto',
          },
        ],
      });
      expect(profile.pools.single.regionFilter, <String>['HK']);
      expect(profile.pools.single.sourceSubscriptionId, isNull);
      expect(profile.loadPoolIdRepairs, isEmpty);
      // StoredState old JSON: no self-heal keys.
      final StoredState state = StoredState.fromJson(<String, dynamic>{});
      expect(state.poolSelfHealSnapshot, isNull);
      expect(state.poolSelfHealHandledFingerprint, isNull);
    });
  });

  group('fallback self-heal', () {
    test('strong evidence splits imported group, restores catch-all', () {
      final RoutingProfile corrupt = _corruptProfile();
      final List<ProxyNode> nodes = _nodes(60);
      // The symptom is the *fallback* pool covering only the
      // imported 12 of 60 nodes. Counting nodes outside every
      // pool reads 0 here because the fixture's AI池 is
      // includeAll and masks the narrowed catch-all, so count
      // outside the fallback pool itself.
      expect(
        nodes
            .where((ProxyNode n) =>
                !corrupt.poolById('pool-proxy')!.nodeIds.contains(n.id))
            .length,
        48,
      );

      final PoolSelfHealResult result =
          healFallbackPool(corrupt, totalNodeCount: nodes.length);
      expect(result.kind, PoolSelfHealKind.healed);
      expect(result.evidence, contains('fallback_source_marked'));
      expect(
        result.evidence,
        contains('fallback_explicit_far_below_total_manual_pin'),
      );
      expect(result.notice, contains('Proxy（订阅）'));
      expect(result.snapshotJson, isNotNull);

      final RoutingProfile healed = result.profile;
      final ExitPool fallback = healed.poolById('pool-proxy')!;
      expect(fallback.name, 'Proxy');
      expect(fallback.includeAll, isTrue);
      expect(fallback.selectorType, SelectorType.auto);
      expect(fallback.selectedNodeId, isNull);
      expect(fallback.sourceSubscriptionId, isNull);
      // Fallback restored in its original position.
      expect(healed.pools.first.id, 'pool-proxy');

      final ExitPool imported = healed.poolById(result.importedPoolId)!;
      expect(imported.id, isNot('pool-proxy'));
      expect(imported.name, 'Proxy（订阅）');
      expect(imported.nodeIds, hasLength(12));
      expect(imported.selectorType, SelectorType.manual);
      expect(imported.selectedNodeId, 'n3');
      expect(imported.sourceSubscriptionId, 'sub-1');

      // References and rules untouched; nothing ungrouped.
      expect(healed.finalPoolId, 'pool-proxy');
      expect(healed.policies.single.poolId, 'pool-proxy');
      expect(healed.policies.single.flowClass.domainSuffixes,
          <String>['example.com']);
      expect(_ungroupedCount(healed, nodes), 0);
      // Healed profile passes the write-path guard.
      assertPoolIdentitiesValid(healed.pools);
    });

    test('two Proxy pools: imported one renamed, catch-all kept', () {
      final RoutingProfile profile = RoutingProfile(
        id: 'p',
        name: '双 Proxy',
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true),
          ExitPool(
            id: 'pool-imported',
            name: 'Proxy',
            nodeIds: const <String>['n0', 'n1'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'n0',
            sourceSubscriptionId: 'sub-1',
          ),
        ],
        finalPoolId: 'pool-proxy',
      );
      final PoolSelfHealResult result =
          healFallbackPool(profile, totalNodeCount: 60);
      expect(result.kind, PoolSelfHealKind.healed);
      expect(result.evidence, contains('duplicate_proxy_name'));
      expect(result.profile.poolById('pool-proxy')!.includeAll, isTrue);
      final ExitPool imported = result.profile.poolById('pool-imported')!;
      expect(imported.name, 'Proxy（订阅）');
      expect(imported.nodeIds, <String>['n0', 'n1']);
    });

    test('intentional narrowing is advised only, never rewritten', () {
      // Explicit 12 of 20, manual pin, no source marker: not
      // far below the total, so this may be user intent.
      final RoutingProfile narrowed = RoutingProfile(
        id: 'p',
        name: '有意收窄',
        pools: <ExitPool>[
          ExitPool(
            id: 'pool-proxy',
            name: 'Proxy',
            nodeIds: <String>[for (int i = 0; i < 12; i++) 'n$i'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'n0',
          ),
        ],
        finalPoolId: 'pool-proxy',
      );
      final PoolSelfHealResult weak =
          healFallbackPool(narrowed, totalNodeCount: 20);
      expect(weak.kind, PoolSelfHealKind.attentionOnly);
      expect(weak.changed, isFalse);
      expect(identical(weak.profile, narrowed), isTrue);
      expect(weak.notice, contains('未自动修改'));

      // Region narrowing and auto explicit pools are plain
      // user configuration: no notice at all.
      final RoutingProfile region = RoutingProfile(
        id: 'p',
        name: '地区收窄',
        pools: <ExitPool>[
          ExitPool(
            id: 'pool-proxy',
            name: 'Proxy',
            regionFilter: const <String>['HK'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'n0',
          ),
        ],
      );
      expect(healFallbackPool(region, totalNodeCount: 60).kind,
          PoolSelfHealKind.none);
      final RoutingProfile autoExplicit = RoutingProfile(
        id: 'p',
        name: '自动精选',
        pools: <ExitPool>[
          ExitPool(
            id: 'pool-proxy',
            name: 'Proxy',
            nodeIds: const <String>['n0', 'n1'],
          ),
        ],
      );
      expect(healFallbackPool(autoExplicit, totalNodeCount: 60).kind,
          PoolSelfHealKind.none);
    });

    test('load applies once, snapshot rolls back, no re-heal', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-heal-');
      addTearDown(() => dir.deleteTemp());
      final StoredState seed = StoredState(
        manualNodes: _nodes(60),
        activeProfile: _corruptProfile(),
      );
      await AppStore(directory: dir).save(seed);

      final StoredState loaded = await AppStore(directory: dir).load();
      expect(loaded.lastPoolSelfHeal?.kind, PoolSelfHealKind.healed);
      expect(loaded.loadNotices.join(), contains('已自动修复兜底池'));
      expect(loaded.poolSelfHealSnapshot, isNotNull);
      expect(
        loaded.activeProfile!.poolById('pool-proxy')!.includeAll,
        isTrue,
      );
      expect(_ungroupedCount(loaded.activeProfile!, _nodes(60)), 0);

      // Second launch: repaired document, no repeated notice.
      final StoredState again = await AppStore(directory: dir).load();
      expect(again.lastPoolSelfHeal, isNull);
      expect(again.loadNotices.join(), isNot(contains('已自动修复兜底池')));
      expect(again.poolSelfHealSnapshot, isNotNull);

      // Rollback restores the pre-heal profile and records the
      // fingerprint as handled, so load does not heal it again.
      expect(again.rollbackPoolSelfHeal(), isTrue);
      expect(
        again.activeProfile!.poolById('pool-proxy')!.sourceSubscriptionId,
        'sub-1',
      );
      expect(applyPoolSelfHealOnLoad(again), isFalse);
      expect(
        again.activeProfile!.poolById('pool-proxy')!.includeAll,
        isFalse,
      );
    });
  });

  group('Clash Proxy group import', () {
    String clashProxy12() {
      final StringBuffer yaml = StringBuffer('proxies:\n');
      for (int i = 0; i < 12; i++) {
        yaml.writeln('  - name: 节点 $i\n'
            '    type: ss\n'
            '    server: s$i.example.com\n'
            '    port: 8388\n'
            '    cipher: aes-256-gcm\n'
            '    password: pw');
      }
      yaml.writeln('proxy-groups:\n'
          '  - name: Proxy\n'
          '    type: select\n'
          '    proxies: [${<String>[
        for (int i = 0; i < 12; i++) '节点 $i'
      ].join(', ')}]\n'
          'rules:\n'
          '  - MATCH,Proxy');
      return yaml.toString();
    }

    RoutingProfile baseWithFallback({bool stamped = false}) => RoutingProfile(
          id: 'local',
          name: '本地',
          pools: <ExitPool>[
            stamped
                ? ExitPool(
                    id: 'pool-proxy',
                    name: 'Proxy',
                    nodeIds: const <String>['old-1'],
                    selectorType: SelectorType.manual,
                    selectedNodeId: 'old-1',
                    sourceSubscriptionId: 'sub-1',
                  )
                : ExitPool(
                    id: 'pool-proxy',
                    name: 'Proxy',
                    includeAll: true,
                  ),
          ],
          finalPoolId: 'pool-proxy',
        );

    test('12-node select Proxy appends, catch-all unchanged', () {
      final ParseResult parsed = parseSubscription(clashProxy12());
      expect(parsed.nodes, hasLength(12));
      final ImportOutcome outcome = applyImportMode(
        parsed,
        ImportMode.nodesAndPools,
        presetProfile: baseWithFallback(),
        sourceSubscriptionId: 'sub-1',
      );
      final List<ExitPool> pools = outcome.profile.pools;
      expect(pools, hasLength(2));
      final ExitPool fallback = pools.first;
      expect(fallback.id, 'pool-proxy');
      expect(fallback.name, 'Proxy');
      expect(fallback.includeAll, isTrue);
      expect(fallback.selectorType, SelectorType.auto);
      expect(fallback.sourceSubscriptionId, isNull);
      final ExitPool imported = pools.last;
      expect(imported.id, isNot(fallback.id));
      expect(imported.name, isNot(fallback.name));
      expect(imported.nodeIds, hasLength(12));
      expect(imported.selectorType, SelectorType.manual);
      expect(imported.sourceSubscriptionId, 'sub-1');
      expect(outcome.profile.finalPoolId, 'pool-proxy');
    });

    test('re-import never replaces a source-marked catch-all', () {
      final ParseResult parsed = parseSubscription(clashProxy12());
      final ImportOutcome outcome = applyImportMode(
        parsed,
        ImportMode.nodesAndPools,
        presetProfile: baseWithFallback(stamped: true),
        sourceSubscriptionId: 'sub-1',
      );
      final ExitPool fallback = outcome.profile.poolById('pool-proxy')!;
      // The corrupt catch-all is left for load-time self-heal;
      // the import must not overwrite it in place.
      expect(fallback.nodeIds, <String>['old-1']);
      expect(fallback.selectedNodeId, 'old-1');
      expect(outcome.profile.pools, hasLength(2));
      expect(outcome.profile.pools.last.name, isNot('Proxy'));
      expect(outcome.profile.pools.last.nodeIds, hasLength(12));
    });
  });
}
