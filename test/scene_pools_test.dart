/// Scene switching keeps user pools, purpose pools follow the
/// scene: built-in scenes preset the AI / streaming / game /
/// social / dev pools their enabled policies bind (include-all
/// by default, members editable) next to the catch-all Proxy
/// pool, policies bind per purpose, and switching scenes merges
/// self-made / region / imported pools, custom policies and
/// their bindings instead of dropping them, while purpose pools
/// the target scene does not preset leave the live list
/// (customized definitions stashed for their return). Legacy
/// single-pool profiles split without changing routing.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';

ProxyNode _node(String id, String name, {String? region}) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      region: region,
    );

List<ProxyNode> _nodes() => <ProxyNode>[
      _node('hk1', 'HK 01', region: 'HK'),
      _node('jp1', 'JP 01', region: 'JP'),
      _node('us1', 'US 01', region: 'US'),
    ];

EngineController _engine() {
  final EngineController engine =
      EngineController(store: MemoryEngineStateStore());
  engine.setNodes(_nodes());
  return engine;
}

FlowPolicy _policy(RoutingProfile profile, String id) =>
    profile.policies.firstWhere((FlowPolicy p) => p.id == id);

/// A pre-purpose-pool recommended wiring: every route policy on
/// the single shared pool, which the user had narrowed by hand.
RoutingProfile _legacyRecommended() {
  final RoutingProfile fresh = recommendedProfile();
  return fresh.copyWith(
    pools: <ExitPool>[
      ExitPool(
        id: kFallbackPoolId,
        name: 'Proxy',
        nodeIds: const <String>['hk1', 'jp1'],
        excludedNodeIds: const <String>['jp1'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'hk1',
      ),
      ExitPool(
        id: 'pool-mine',
        name: '我的池',
        nodeIds: const <String>['us1'],
      ),
    ],
    policies: fresh.policies
        .map((FlowPolicy p) => p.action.type == FlowActionType.route
            ? p.copyWith(
                poolId: p.id == 'policy-social' ? 'pool-mine' : kFallbackPoolId)
            : p)
        .toList(),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('purpose pools preset', () {
    test('multi-pool scenes preset purpose pools, policies bind per purpose',
        () {
      const Map<String, List<String>> expectedPools = <String, List<String>>{
        'preset-daily': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kGamePoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        'preset-streaming': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kGamePoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        'preset-game': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kGamePoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        // Games ship disabled: no 游戏池 until the policy is on.
        'preset-recommended': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        'preset-privacy': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        // Streaming / entertainment / games off; 社交池 stays for
        // the communication policy.
        'preset-work': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
      };
      for (final RoutingProfile scene in <RoutingProfile>[
        recommendedProfile(),
        ...scenarioProfiles()
            .where((RoutingProfile p) => p.id != 'preset-minimal'),
      ]) {
        expect(
          scene.pools.map((ExitPool p) => p.id).toList(),
          expectedPools[scene.id],
          reason: scene.id,
        );
        // Default membership is every node; members stay editable.
        expect(scene.pools.every((ExitPool p) => p.includeAll), isTrue,
            reason: scene.id);
        expect(scene.finalPoolId, kFallbackPoolId, reason: scene.id);
        expect(_policy(scene, 'policy-ai').poolId, kAiPoolId);
        expect(_policy(scene, 'policy-streaming').poolId, kStreamingPoolId);
        expect(_policy(scene, 'policy-entertainment').poolId, kStreamingPoolId);
        expect(_policy(scene, 'policy-games').poolId, kGamePoolId);
        expect(_policy(scene, 'policy-social').poolId, kSocialPoolId);
        expect(_policy(scene, 'policy-communication').poolId, kSocialPoolId);
        expect(_policy(scene, 'policy-dev').poolId, kDevPoolId);
        expect(_policy(scene, 'policy-google').poolId, kDevPoolId);
        // No purpose pool of their own: catch-all.
        expect(_policy(scene, 'policy-mail').poolId, kFallbackPoolId);
        expect(_policy(scene, 'policy-crypto').poolId, kFallbackPoolId);
        expect(_policy(scene, 'policy-amazon').poolId, kFallbackPoolId);
      }
    });

    test('minimal / global / direct preset only the catch-all pool', () {
      for (final RoutingProfile scene in <RoutingProfile>[
        minimalProfile(),
        globalProfile(),
        directProfile(),
      ]) {
        expect(scene.pools.map((ExitPool p) => p.id), <String>[kFallbackPoolId],
            reason: scene.id);
      }
    });

    test('compiled rules exit via the purpose pools', () {
      // Daily enables the games policy and its rule-sets.
      final RoutingProfile profile = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-daily');
      final Map<String, dynamic> config = compileConfig(profile, _nodes());
      final List<Map<String, dynamic>> outbounds =
          (config['outbounds'] as List).cast<Map<String, dynamic>>();
      final Map<String, Map<String, dynamic>> byTag =
          <String, Map<String, dynamic>>{
        for (final Map<String, dynamic> o in outbounds) o['tag'] as String: o,
      };
      for (final String tag in <String>[
        'Proxy',
        'AI池',
        '流媒体池',
        '游戏池',
        '社交池',
        '开发池',
      ]) {
        expect(byTag[tag]?['type'], 'urltest', reason: tag);
        expect(byTag[tag]?['outbounds'],
            containsAll(<String>['HK 01', 'JP 01', 'US 01']),
            reason: tag);
      }
      final Map<String, dynamic> route =
          (config['route'] as Map).cast<String, dynamic>();
      expect(route['final'], 'Proxy');
      final List<Map<String, dynamic>> rules =
          (route['rules'] as List).cast<Map<String, dynamic>>();
      String outboundOf(String ruleSet) =>
          rules.firstWhere((Map<String, dynamic> r) =>
              (r['rule_set'] as List?)?.contains(ruleSet) ==
              true)['outbound'] as String;
      expect(outboundOf('geosite-openai'), 'AI池');
      expect(outboundOf('geosite-youtube'), '流媒体池');
      expect(outboundOf('geosite-category-games'), '游戏池');
      expect(outboundOf('geosite-telegram'), '社交池');
      expect(outboundOf('geosite-github'), '开发池');
    });

    test('purpose pool members are editable per pool', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-recommended');
      expect(engine.poolMembers(engine.profile.poolById(kAiPoolId)!),
          hasLength(3));
      engine.upsertPool(ExitPool(
        id: kAiPoolId,
        name: 'AI池',
        regionFilter: const <String>['US'],
      ));
      expect(
        engine
            .poolMembers(engine.profile.poolById(kAiPoolId)!)
            .map((ProxyNode n) => n.id),
        <String>['us1'],
      );
      // Other pools are untouched.
      expect(engine.poolMembers(engine.profile.poolById(kStreamingPoolId)!),
          hasLength(3));
    });
  });

  group('scene switch preserves user pools and bindings', () {
    test('self-made / region / imported / chain pools and bindings survive',
        () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-recommended');
      engine.upsertPool(ExitPool(
          id: 'pool-1700000000000',
          name: '自建池',
          nodeIds: const <String>['hk1']));
      engine.upsertPool(ExitPool(
          id: 'region-pool-HK',
          name: '香港池',
          nodeIds: const <String>['hk1'],
          regionFilter: const <String>['HK']));
      engine.upsertPool(ExitPool(
          id: 'pool-importedhash',
          name: '机场分组',
          nodeIds: const <String>['jp1', 'us1'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'us1'));
      engine.upsertPool(ExitPool(
        id: 'chain-1700000000000',
        name: '代理链',
        nodeIds: const <String>['hk1', 'us1'],
        chainNodeIds: const <String>['hk1', 'us1'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'us1',
      ));
      // Bindings the user chose: AI via the region pool, streaming
      // with a chain + fallback pool, final exit via the imported
      // group, plus a custom policy on the self-made pool.
      engine.updatePolicy('policy-ai', poolId: 'region-pool-HK');
      engine.applyProfile(engine.profile.copyWith(
        finalPoolId: 'pool-importedhash',
        policies: engine.profile.policies
            .map((FlowPolicy p) => p.id == 'policy-streaming'
                ? p.copyWith(
                    chainPoolId: 'chain-1700000000000',
                    fallbackPoolId: 'pool-1700000000000',
                  )
                : p)
            .toList(),
      ));
      engine.addFlowClassPolicy(FlowClass(
        id: 'class-custom',
        name: '我的规则',
        domainSuffixes: const <String>['example.com'],
      ));
      final FlowPolicy custom = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.name == '我的规则');
      engine.updatePolicy(custom.id, poolId: 'pool-1700000000000');

      engine.selectPreset('preset-privacy');
      expect(engine.profile.id, 'preset-privacy');
      for (final String id in <String>[
        'pool-1700000000000',
        'region-pool-HK',
        'pool-importedhash',
        'chain-1700000000000',
        kAiPoolId,
        kStreamingPoolId,
        kFallbackPoolId,
      ]) {
        expect(engine.profile.poolById(id), isNotNull, reason: id);
      }
      // 隐私 ships the games policy disabled: no 游戏池.
      expect(engine.profile.poolById(kGamePoolId), isNull);
      expect(engine.profile.poolById('chain-1700000000000')!.chainNodeIds,
          <String>['hk1', 'us1']);
      expect(_policy(engine.profile, 'policy-ai').poolId, 'region-pool-HK');
      final FlowPolicy streaming = _policy(engine.profile, 'policy-streaming');
      expect(streaming.poolId, kStreamingPoolId);
      expect(streaming.chainPoolId, 'chain-1700000000000');
      expect(streaming.fallbackPoolId, 'pool-1700000000000');
      expect(engine.profile.finalPoolId, 'pool-importedhash');
      expect(engine.profile.finalDirect, isFalse);
      final FlowPolicy keptCustom = _policy(engine.profile, custom.id);
      expect(keptCustom.poolId, 'pool-1700000000000');

      // Final-direct scene: pools and bindings still survive, the
      // scene's direct catch-all wins over the user final pool.
      engine.selectPreset('preset-streaming');
      expect(engine.profile.finalDirect, isTrue);
      expect(engine.profile.preservedFinalPoolId, 'pool-importedhash');
      expect(engine.profile.poolById('region-pool-HK'), isNotNull);
      expect(_policy(engine.profile, 'policy-ai').poolId, 'region-pool-HK');
      expect(_policy(engine.profile, custom.id).poolId, 'pool-1700000000000');

      // Minimal: user pools + custom policy survive; pristine
      // purpose pools are dropped (recreated by the next
      // multi-pool scene) instead of accumulating urltest groups.
      engine.selectPreset('preset-minimal');
      expect(engine.profile.poolById('region-pool-HK'), isNotNull);
      expect(engine.profile.poolById('pool-importedhash'), isNotNull);
      expect(_policy(engine.profile, custom.id).poolId, 'pool-1700000000000');
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(engine.profile.poolById(kDevPoolId), isNull);
      // The AI binding is stashed (persisted) while minimal has
      // no AI policy, and the final exit is restored.
      expect(
        engine.profile.preservedPolicyBindings['policy-ai']?.poolId,
        'region-pool-HK',
      );
      expect(engine.profile.finalPoolId, 'pool-importedhash');
      expect(engine.profile.preservedFinalPoolId, isNull);
      final RoutingProfile restored =
          RoutingProfile.fromJson(engine.profile.toJson());
      expect(restored.preservedPolicyBindings['policy-ai']?.poolId,
          'region-pool-HK');

      engine.selectPreset('preset-daily');
      expect(engine.profile.poolById(kAiPoolId)!.includeAll, isTrue);
      expect(_policy(engine.profile, 'policy-ai').poolId, 'region-pool-HK');
      expect(engine.profile.finalPoolId, 'pool-importedhash');
    });

    test('customized purpose pool is stashed in single-pool scenes', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-recommended');
      engine.upsertPool(ExitPool(
        id: kAiPoolId,
        name: 'AI池',
        nodeIds: const <String>['us1'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'us1',
      ));
      engine.selectPreset('preset-global');
      // No purpose pool rides along in the live list; the
      // customized definition is stashed, not lost.
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(engine.profile.poolById(kSocialPoolId), isNull);
      final ExitPool stashed = engine.profile.preservedBuiltinPools[kAiPoolId]!;
      expect(stashed.nodeIds, <String>['us1']);
      expect(stashed.includeAll, isFalse);
      expect(stashed.selectedNodeId, 'us1');

      engine.selectPreset('preset-work');
      expect(engine.profile.poolById(kAiPoolId)!.nodeIds, <String>['us1']);
      expect(engine.profile.poolById(kAiPoolId)!.selectedNodeId, 'us1');
      expect(engine.profile.poolById(kSocialPoolId)!.includeAll, isTrue);
      expect(
          engine.profile.preservedBuiltinPools.containsKey(kAiPoolId), isFalse);
    });

    test('custom rule-set policy and its set survive a scene switch', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-recommended');
      engine.applyProfile(engine.profile.copyWith(
        policies: <FlowPolicy>[
          ...engine.profile.policies,
          FlowPolicy(
            id: 'pol-custom-1',
            name: '我的规则集',
            flowClass: FlowClass(
              id: 'class-custom-set',
              name: '我的规则集',
              ruleSetTags: const <String>['custom-mine'],
            ),
            poolId: kAiPoolId,
          ),
        ],
        ruleSets: <RuleSetRef>[
          ...engine.profile.ruleSets,
          const RuleSetRef(
            tag: 'custom-mine',
            url: 'https://example.com/mine.srs',
            sourceId: 'custom-single',
          ),
        ],
      ));
      engine.selectPreset('preset-minimal');
      expect(_policy(engine.profile, 'pol-custom-1').poolId, kAiPoolId);
      // The pool the preserved policy references is kept too.
      expect(engine.profile.poolById(kAiPoolId), isNotNull);
      expect(
        engine.profile.ruleSets.map((RuleSetRef r) => r.tag),
        contains('custom-mine'),
      );
    });

    test('user scene applies exactly as saved', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-recommended');
      final RoutingProfile saved = engine.profile.clone().copyWith(
            id: 'user-scene-1',
            name: '家里',
          );
      engine.upsertPool(ExitPool(
          id: 'pool-later', name: '后来建的池', nodeIds: const <String>['hk1']));
      engine.applyUserScenario(saved);
      expect(engine.profile.id, 'user-scene-1');
      expect(engine.profile.poolById('pool-later'), isNull);
    });
  });

  group('legacy single-pool compatibility', () {
    test('migration splits the shared pool without changing routing', () {
      final RoutingProfile migrated =
          migrateLegacyProfile(_legacyRecommended());
      // 推荐 ships games disabled, so the split gains no 游戏池；
      // enabling the games policy heals it back.
      expect(migrated.poolById(kGamePoolId), isNull);
      for (final String id in <String>[
        kAiPoolId,
        kStreamingPoolId,
        kSocialPoolId,
        kDevPoolId,
      ]) {
        final ExitPool pool = migrated.poolById(id)!;
        // Membership, exclusions and the manual pick are inherited
        // from the old shared pool, not widened to every node.
        expect(pool.nodeIds, <String>['hk1', 'jp1'], reason: id);
        expect(pool.excludedNodeIds, <String>['jp1'], reason: id);
        expect(pool.includeAll, isFalse, reason: id);
        expect(pool.selectorType, SelectorType.manual, reason: id);
        expect(pool.selectedNodeId, 'hk1', reason: id);
      }
      expect(_policy(migrated, 'policy-ai').poolId, kAiPoolId);
      expect(_policy(migrated, 'policy-streaming').poolId, kStreamingPoolId);
      expect(_policy(migrated, 'policy-games').poolId, kGamePoolId);
      expect(_policy(migrated, 'policy-dev').poolId, kDevPoolId);
      // A binding to the user's own pool is not rewritten.
      expect(_policy(migrated, 'policy-social').poolId, 'pool-mine');
      expect(migrated.poolById('pool-mine'), isNotNull);
      expect(_policy(migrated, 'policy-mail').poolId, kFallbackPoolId);
      expect(migrated.finalPoolId, kFallbackPoolId);

      // Idempotent: migrating again changes nothing.
      final RoutingProfile again = migrateLegacyProfile(migrated);
      expect(again.pools.length, migrated.pools.length);
      expect(_policy(again, 'policy-ai').poolId, kAiPoolId);
      expect(_policy(again, 'policy-social').poolId, 'pool-mine');
    });

    test('deleted purpose pool is not resurrected; referenced one heals', () {
      final RoutingProfile fresh = recommendedProfile();
      final RoutingProfile deleted = fresh.copyWith(
        pools: fresh.pools.where((ExitPool p) => p.id != kDevPoolId).toList(),
        policies: fresh.policies
            .map((FlowPolicy p) => p.poolId == kDevPoolId
                ? p.copyWith(poolId: kFallbackPoolId)
                : p)
            .toList(),
      );
      expect(migrateLegacyProfile(deleted).poolById(kDevPoolId), isNull);

      final RoutingProfile dangling = fresh.copyWith(
        pools: fresh.pools.where((ExitPool p) => p.id != kAiPoolId).toList(),
      );
      final RoutingProfile healed = migrateLegacyProfile(dangling);
      expect(healed.poolById(kAiPoolId)!.includeAll, isTrue);
    });

    test('switching from an unmigrated legacy wiring inherits membership', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.applyProfile(_legacyRecommended());
      engine.selectPreset('preset-daily');
      final ExitPool ai = engine.profile.poolById(kAiPoolId)!;
      expect(ai.nodeIds, <String>['hk1', 'jp1']);
      expect(ai.excludedNodeIds, <String>['jp1']);
      expect(_policy(engine.profile, 'policy-ai').poolId, kAiPoolId);
      expect(_policy(engine.profile, 'policy-social').poolId, 'pool-mine');
      expect(engine.profile.poolById('pool-mine'), isNotNull);
    });

    test('old JSON round-trips and migrates', () {
      final Map<String, dynamic> json = _legacyRecommended().toJson();
      final RoutingProfile restored = RoutingProfile.fromJson(json);
      expect(restored.pools, hasLength(2));
      final RoutingProfile migrated = migrateLegacyProfile(restored);
      expect(migrated.poolById(kGamePoolId), isNull);
      expect(_policy(migrated, 'policy-games').poolId, kGamePoolId);
    });
  });

  group('scene preview diff', () {
    test('reports added purpose pools and binding changes', () {
      final RoutingProfile daily = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-daily');
      final List<String> diff = profileDiffLines(minimalProfile(), daily);
      expect(
        diff.any((String l) =>
            l.contains('新增出口池') && l.contains('AI池') && l.contains('游戏池')),
        isTrue,
      );
      final List<String> legacyDiff =
          profileDiffLines(_legacyRecommended(), daily);
      expect(
        legacyDiff.any((String l) =>
            l.contains('策略出口池变化') && l.contains('「AI 服务」Proxy → AI池')),
        isTrue,
      );
      // The user-pool binding survives the switch, so the preview
      // must not promise it changes.
      expect(
        legacyDiff.any((String l) => l.contains('「社交」')),
        isFalse,
      );
    });
  });
}
