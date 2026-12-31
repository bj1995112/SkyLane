/// Regression: switching built-in scenes left exit pools behind
/// that the target scene does not preset (customized purpose
/// pools rode into 极简， and scenes kept pools whose policies
/// they disable). Built-in purpose *template* pools must
/// follow the scene — removed when the scene does not preset
/// them, restored (with user edits) when a scene that presets
/// them returns — while self-made / region / imported / chain
/// pools always stay. Under the v2 one-rule-one-pool model each
/// route rule also owns a dedicated pool cloned from a template
/// (`generatedByRule` / `originRuleId`); those are user assets
/// tied to the rule (or its stashed scene binding), so they
/// stay live across scenes — exactly one per rule, never
/// re-cloned or accumulated by a switch — even when the
/// template they came from leaves.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

EngineController _engine() {
  final EngineController engine =
      EngineController(store: MemoryEngineStateStore());
  engine.setNodes(<ProxyNode>[_node('hk1', 'HK 01'), _node('us1', 'US 01')]);
  return engine;
}

List<String> _poolIds(EngineController engine) =>
    engine.profile.pools.map((ExitPool p) => p.id).toList();

/// The dedicated pools a 日常/隐私/全功能 switch clones, one per
/// route rule, in policy order. Disabled route rules （游戏 /
/// 加密货币 / 亚马逊 in 日常） own one too: the pool belongs to
/// the rule, not to its enabled state.
const List<String> _dedicatedPoolIds = <String>[
  'pool-rule-policy-ai',
  'pool-rule-policy-streaming',
  'pool-rule-policy-social',
  'pool-rule-policy-dev',
  'pool-rule-policy-google',
  'pool-rule-policy-games',
  'pool-rule-policy-communication',
  'pool-rule-policy-entertainment',
  'pool-rule-policy-mail',
  'pool-rule-policy-crypto',
  'pool-rule-policy-amazon',
];

/// Edit a stashed template definition the way the proxy page
/// template fold does: write the stash, never revive it live.
void _editTemplate(EngineController engine, ExitPool pool) {
  engine.applyProfile(engine.profile.copyWith(
    preservedBuiltinPools: <String, ExitPool>{
      ...engine.profile.preservedBuiltinPools,
      pool.id: pool,
    },
  ));
}

ExitPool _dedicated(EngineController engine, String policyId) =>
    engine.profile.pools.singleWhere(
        (ExitPool p) => p.generatedByRule && p.originRuleId == policyId);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('scene templates preset only their own purpose pools', () {
    test('pool set follows the scene enabled policies', () {
      final Map<String, List<String>> expected = <String, List<String>>{
        'preset-minimal': <String>[kFallbackPoolId],
        'preset-daily': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kGamePoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        // Games policy ships disabled here: no 游戏池.
        'preset-privacy': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        // 全功能模板： every policy on, so every purpose pool.
        'preset-full': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kGamePoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        'preset-global': <String>[kFallbackPoolId],
        'preset-direct': <String>[kFallbackPoolId],
      };
      for (final RoutingProfile scene in selectablePresetProfiles()) {
        expect(
            scene.pools.map((ExitPool p) => p.id).toList(), expected[scene.id],
            reason: scene.id);
      }
    });
  });

  group('scene switch removes non-scene purpose pools', () {
    test('customized purpose pools do not ride into minimal, edits return', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      // Everyday edits that used to mark pools "customized" and
      // make them stick around forever: a manual pick in AI池 and
      // narrowed streaming membership.
      _editTemplate(
          engine,
          engine.profile.preservedBuiltinPools[kAiPoolId]!.copyWith(
              selectorType: SelectorType.manual, selectedNodeId: 'us1'));
      _editTemplate(
          engine,
          ExitPool(
            id: kStreamingPoolId,
            name: '流媒体池',
            nodeIds: const <String>['hk1'],
          ));
      engine.upsertPool(ExitPool(
          id: 'pool-1700000000000',
          name: '自建池',
          nodeIds: const <String>['hk1']));
      engine.upsertPool(ExitPool(
          id: 'pool-importedhash',
          name: '机场分组',
          nodeIds: const <String>['us1'],
          sourceSubscriptionId: 'sub-1'));

      engine.selectPreset('preset-minimal');
      // No purpose *template* rides into 极简. The rules' own
      // dedicated pools stay (their bindings are stashed with
      // them, so edits survive the round trip), as do the
      // self-made / imported pools — exactly the same set, no
      // re-cloning on the way through.
      expect(_poolIds(engine), <String>[
        kFallbackPoolId,
        ..._dedicatedPoolIds,
        'pool-1700000000000',
        'pool-importedhash',
      ]);
      for (final String id in <String>[
        kAiPoolId,
        kStreamingPoolId,
        kGamePoolId,
        kSocialPoolId,
        kDevPoolId,
      ]) {
        expect(engine.profile.poolById(id), isNull, reason: id);
      }
      // Customized template definitions are stashed, not lost.
      expect(engine.profile.preservedBuiltinPools[kAiPoolId]?.selectedNodeId,
          'us1');
      expect(engine.profile.preservedBuiltinPools[kStreamingPoolId]?.nodeIds,
          <String>['hk1']);

      // Passing through another single-pool scene keeps the stash
      // and does not accumulate dedicated clones.
      engine.selectPreset('preset-global');
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(_poolIds(engine), <String>[
        kFallbackPoolId,
        ..._dedicatedPoolIds,
        'pool-1700000000000',
        'pool-importedhash',
      ]);

      engine.selectPreset('preset-daily');
      // Templates stay stashed clone sources in every scene;
      // customized definitions return intact there.
      expect(engine.profile.poolById(kAiPoolId), isNull);
      final ExitPool ai = engine.profile.preservedBuiltinPools[kAiPoolId]!;
      expect(ai.selectorType, SelectorType.manual);
      expect(ai.selectedNodeId, 'us1');
      expect(engine.profile.preservedBuiltinPools[kStreamingPoolId]!.nodeIds,
          <String>['hk1']);
      // Pristine templates are recreated fresh in the stash.
      expect(engine.profile.preservedBuiltinPools[kSocialPoolId]!.includeAll,
          isTrue);
      // Editing a template never propagates into a rule's
      // dedicated pool: the AI rule still exits via its own
      // pristine clone, bound by id, exactly one of it.
      final ExitPool aiDedicated = _dedicated(engine, 'policy-ai');
      expect(aiDedicated.id, 'pool-rule-policy-ai');
      expect(aiDedicated.originPoolId, kAiPoolId);
      expect(aiDedicated.includeAll, isTrue);
      expect(aiDedicated.selectorType, SelectorType.auto);
      expect(aiDedicated.selectedNodeId, isNull);
      expect(
        engine.profile.policies
            .firstWhere((FlowPolicy p) => p.id == 'policy-ai')
            .poolId,
        aiDedicated.id,
      );
      // Live: fallback + 11 dedicated + 2 user pools; 5 templates
      // stashed. No duplicates.
      expect(engine.profile.pools, hasLength(14));
      expect(_poolIds(engine).toSet(), hasLength(14));
      expect(engine.profile.preservedBuiltinPools, hasLength(5));
    });

    test('privacy scene drops game pool, daily restores customized', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      _editTemplate(
          engine,
          ExitPool(
            id: kStreamingPoolId,
            name: '流媒体池',
            nodeIds: const <String>['us1'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'us1',
          ));

      // 隐私 presets no 游戏池 template (games policy disabled).
      // Templates are stashed clone sources in every scene, so
      // the live list is fallback + dedicated pools only —
      // including the disabled games rule's own pool, which is
      // not the 游戏池 template.
      engine.selectPreset('preset-privacy');
      expect(_poolIds(engine), <String>[
        kFallbackPoolId,
        ..._dedicatedPoolIds,
      ]);
      expect(engine.profile.preservedBuiltinPools[kStreamingPoolId]!.nodeIds,
          <String>['us1']);
      expect(engine.profile.poolById(kGamePoolId), isNull);
      expect(_dedicated(engine, 'policy-games').originPoolId, kGamePoolId);
      expect(
        engine.profile.policies
            .firstWhere((FlowPolicy p) => p.id == 'policy-games')
            .poolId,
        'pool-rule-policy-games',
      );

      engine.selectPreset('preset-daily');
      expect(engine.profile.poolById(kStreamingPoolId), isNull);
      expect(engine.profile.preservedBuiltinPools[kStreamingPoolId]!.nodeIds,
          <String>['us1']);
      expect(engine.profile.poolById(kGamePoolId), isNull);
      expect(engine.profile.preservedBuiltinPools[kGamePoolId], isNotNull);
      // Round trip re-clones nothing: fallback + 11 dedicated
      // live, 5 templates stashed.
      expect(engine.profile.pools, hasLength(12));
      expect(_poolIds(engine).toSet(), hasLength(12));
      expect(engine.profile.preservedBuiltinPools, hasLength(5));
    });

    test(
        'enabling a disabled scene policy uses its dedicated pool, '
        'template stays stashed', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      // Customize both layers: the 游戏池 template (future clones /
      // final only) and the games rule's own dedicated pool
      // (where the rule actually exits).
      _editTemplate(
          engine,
          ExitPool(
            id: kGamePoolId,
            name: '游戏池',
            nodeIds: const <String>['hk1'],
          ));
      engine.upsertPool(_dedicated(engine, 'policy-games')
          .copyWith(nodeIds: const <String>['hk1'], includeAll: false));
      engine.selectPreset('preset-privacy');
      expect(engine.profile.poolById(kGamePoolId), isNull);
      expect(engine.profile.preservedBuiltinPools[kGamePoolId]?.nodeIds,
          <String>['hk1']);
      expect(_dedicated(engine, 'policy-games').nodeIds, <String>['hk1']);

      // Enabling the rule needs no template heal: it exits via
      // its dedicated pool, edits intact, and the customized
      // template definition remains stashed for 日常.
      engine.setPolicyEnabled('policy-games', true);
      final FlowPolicy games = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-games');
      expect(games.enabled, isTrue);
      expect(games.poolId, 'pool-rule-policy-games');
      expect(_dedicated(engine, 'policy-games').nodeIds, <String>['hk1']);
      expect(engine.profile.poolById(kGamePoolId), isNull);
      expect(engine.profile.preservedBuiltinPools[kGamePoolId]?.nodeIds,
          <String>['hk1']);

      engine.selectPreset('preset-daily');
      expect(engine.profile.poolById(kGamePoolId), isNull);
      expect(engine.profile.preservedBuiltinPools[kGamePoolId]!.nodeIds,
          <String>['hk1']);
      expect(_dedicated(engine, 'policy-games').nodeIds, <String>['hk1']);
      expect(engine.profile.pools, hasLength(12));
      expect(_poolIds(engine).toSet(), hasLength(12));
    });

    test('builtin final exit is stashed, not left behind in minimal', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      engine.applyProfile(engine.profile.copyWith(finalPoolId: kAiPoolId));

      engine.selectPreset('preset-minimal');
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(engine.profile.finalPoolId, kFallbackPoolId);

      engine.selectPreset('preset-daily');
      expect(engine.profile.finalPoolId, kAiPoolId);
      expect(engine.profile.poolById(kAiPoolId), isNotNull);
    });

    test('pristine pool referenced only as fallback does not ride along', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      engine.applyProfile(engine.profile.copyWith(
        policies: engine.profile.policies
            .map((FlowPolicy p) => p.id == 'policy-streaming'
                ? p.copyWith(fallbackPoolId: kGamePoolId)
                : p)
            .toList(),
      ));

      engine.selectPreset('preset-minimal');
      expect(engine.profile.poolById(kGamePoolId), isNull);

      engine.selectPreset('preset-daily');
      final FlowPolicy streaming = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-streaming');
      expect(streaming.fallbackPoolId, kGamePoolId);
      expect(engine.profile.poolById(kGamePoolId), isNotNull);
    });

    test('pool a live custom policy references stays', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      engine.addFlowClassPolicy(FlowClass(
        id: 'class-custom',
        name: '我的规则',
        domainSuffixes: const <String>['example.com'],
      ));
      final FlowPolicy custom = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.name == '我的规则');
      // Picking the AI池 template clones it into the custom
      // rule's own dedicated pool; the rule never binds the
      // template itself.
      engine.updatePolicy(custom.id, poolId: kAiPoolId);
      final ExitPool customDedicated = _dedicated(engine, custom.id);
      expect(customDedicated.id, isNot(kAiPoolId));
      expect(customDedicated.originPoolId, kAiPoolId);
      expect(
        engine.profile.policies
            .firstWhere((FlowPolicy p) => p.id == custom.id)
            .poolId,
        customDedicated.id,
      );

      engine.selectPreset('preset-minimal');
      // The custom policy survives the switch, so its dedicated
      // pool must too; the pristine AI池 template does not ride
      // along just because the clone came from it.
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(engine.profile.poolById(customDedicated.id), isNotNull);
      expect(_dedicated(engine, custom.id).id, customDedicated.id);
      expect(
        engine.profile.policies
            .firstWhere((FlowPolicy p) => p.id == custom.id)
            .poolId,
        customDedicated.id,
      );
    });
  });

  group('persisted residue is cleaned on load migration', () {
    test('minimal profile with leftover purpose pools is pruned + stashed', () {
      final RoutingProfile persisted = minimalProfile().copyWith(
        pools: <ExitPool>[
          proxyPool(),
          ExitPool(
            id: kAiPoolId,
            name: 'AI池',
            nodeIds: const <String>['us1'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'us1',
          ),
          ExitPool(id: kSocialPoolId, name: '社交池', includeAll: true),
          ExitPool(
              id: 'pool-mine', name: '我的池', nodeIds: const <String>['hk1']),
        ],
      );
      final RoutingProfile migrated = migrateLegacyProfile(persisted);
      expect(migrated.pools.map((ExitPool p) => p.id),
          <String>[kFallbackPoolId, 'pool-mine']);
      // Customized definition survives in the stash across JSON.
      final RoutingProfile restored =
          RoutingProfile.fromJson(migrated.toJson());
      expect(restored.preservedBuiltinPools[kAiPoolId]?.selectedNodeId, 'us1');
      // Pristine templates are stashed as clone sources too —
      // the live list never carries them unreferenced.
      expect(restored.poolById(kSocialPoolId), isNull);
      expect(
          restored.preservedBuiltinPools[kSocialPoolId]?.includeAll, isTrue);
    });
  });

  group('scene preview diff', () {
    test('reports purpose pools the target scene removes', () {
      final RoutingProfile daily = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-daily');
      final RoutingProfile privacy = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-privacy');
      final List<String> diff = profileDiffLines(daily, privacy);
      expect(
        diff.any((String l) =>
            l.contains('移除出口池') &&
            l.contains('游戏池') &&
            !l.contains('流媒体池') &&
            !l.contains('社交池')),
        isTrue,
        reason: diff.join('\n'),
      );
      final List<String> toMinimal = profileDiffLines(daily, minimalProfile());
      expect(
        toMinimal.any((String l) => l.contains('移除出口池') && l.contains('AI池')),
        isTrue,
        reason: toMinimal.join('\n'),
      );
    });
  });
}
