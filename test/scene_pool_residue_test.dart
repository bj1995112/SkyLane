/// Regression: switching built-in scenes left rules and exit
/// pools behind that the target scene does not preset.
/// Template source marking decides: applying a built-in
/// template stamps its rules and dedicated pools
/// (`sourceTemplateId`); switching to a scene without an
/// unmodified template rule cancels it and stashes its
/// dedicated pool out of the live list (not shown, not
/// probed, restored as the same pool on return). Modified
/// template rules and user rules (incl. stock unmarked data)
/// are retained; built-in purpose template pools follow the
/// scene via the template stash. Exactly one dedicated pool
/// per rule, never re-cloned or accumulated by a switch.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_store.dart' show SubscriptionTemplate;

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
      // No purpose *template* rides into 极简, and the
      // unmodified template rules are cancelled: their
      // dedicated pools leave the live list for the scene
      // stash (not shown, not probed), while self-made /
      // imported pools stay live.
      expect(_poolIds(engine), <String>[
        kFallbackPoolId,
        'pool-1700000000000',
        'pool-importedhash',
      ]);
      expect(engine.profile.preservedScenePools.keys.toSet(),
          _dedicatedPoolIds.toSet());
      expect(engine.profile.homePools.map((ExitPool p) => p.id),
          isNot(contains('pool-rule-policy-ai')));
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
        'pool-1700000000000',
        'pool-importedhash',
      ]);
      expect(engine.profile.preservedScenePools, hasLength(11));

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

    test('fallback wiring marks the rule modified and it is retained', () {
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
      // The engine diff marks the streaming rule modified, so
      // it (and the fallback pool it references) survives into
      // 极简 as a user rule instead of being cancelled.
      final FlowPolicy marked = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-streaming');
      expect(marked.sourceTemplateId, 'preset-daily');
      expect(marked.sourceModified, isTrue);

      engine.selectPreset('preset-minimal');
      final FlowPolicy kept = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-streaming');
      expect(kept.fallbackPoolId, kGamePoolId);
      expect(engine.profile.poolById(kGamePoolId), isNotNull);
      // Unmodified neighbours are still cancelled + stashed.
      expect(engine.profile.poolById('pool-rule-policy-ai'), isNull);
      expect(
          engine.profile.preservedScenePools['pool-rule-policy-ai'], isNotNull);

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
      expect(restored.preservedBuiltinPools[kSocialPoolId]?.includeAll, isTrue);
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

  group('template source marking scene switch', () {
    test('full -> minimal cancels unmodified rules, pools stashed', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
      // Applying the template stamps rules and dedicated pools.
      final FlowPolicy ai = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-ai');
      expect(ai.sourceTemplateId, 'preset-full');
      expect(ai.sourceModified, isFalse);
      expect(_dedicated(engine, 'policy-ai').sourceTemplateId, 'preset-full');
      expect(engine.profile.pools, hasLength(12));

      final SceneSwitchPreview preview =
          engine.previewSceneSwitch('preset-minimal')!;
      expect(preview.landed.id, 'preset-minimal');
      expect(preview.cancelledCount, 14);
      expect(preview.modifiedCount, 0);
      expect(preview.retainedUserRuleCount, 0);
      expect(preview.stashedPoolCount, 11);
      expect(preview.lines.any((String l) => l.contains('取消未修改的模板规则')), isTrue);

      engine.selectPreset('preset-minimal');
      expect(engine.profile.policies.map((FlowPolicy p) => p.id).toList(),
          <String>['policy-private', 'policy-ads', 'policy-cn']);
      expect(
          engine.profile.policies
              .every((FlowPolicy p) => p.sourceTemplateId == 'preset-minimal'),
          isTrue);
      expect(_poolIds(engine), <String>[kFallbackPoolId]);
      expect(engine.profile.preservedScenePools.keys.toSet(),
          _dedicatedPoolIds.toSet());
      // Stashed pools are not shown on home.
      expect(engine.profile.homePools.map((ExitPool p) => p.id).toList(),
          <String>[kFallbackPoolId]);
    });

    test('minimal -> full restores the same dedicated pools', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
      // Edit a dedicated pool's probe URL only: not a
      // modification, but the definition must round-trip.
      engine.upsertPool(_dedicated(engine, 'policy-ai')
          .copyWith(urltestUrl: 'https://example.com/generate_204'));
      expect(
          engine.profile.policies
              .firstWhere((FlowPolicy p) => p.id == 'policy-ai')
              .sourceModified,
          isFalse);
      final Map<String, String> beforeJson = <String, String>{
        for (final ExitPool pool in engine.profile.pools)
          if (pool.generatedByRule) pool.id: pool.name,
      };
      engine.selectPreset('preset-minimal');
      expect(engine.profile.preservedScenePools, hasLength(11));

      final SceneSwitchPreview preview =
          engine.previewSceneSwitch('preset-full')!;
      expect(preview.restoredPoolCount, 11);
      expect(preview.cancelledCount, 0);

      engine.selectPreset('preset-full');
      expect(engine.profile.preservedScenePools, isEmpty);
      expect(engine.profile.pools, hasLength(12));
      expect(_poolIds(engine).toSet(), hasLength(12));
      for (final String id in _dedicatedPoolIds) {
        expect(engine.profile.poolById(id)?.name, beforeJson[id], reason: id);
      }
      expect(_dedicated(engine, 'policy-ai').urltestUrl,
          'https://example.com/generate_204');
      expect(
          engine.profile.policies
              .firstWhere((FlowPolicy p) => p.id == 'policy-ai')
              .poolId,
          'pool-rule-policy-ai');
    });

    test('repeated full/minimal switches do not accumulate', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      for (int round = 0; round < 3; round++) {
        engine.selectPreset('preset-full');
        expect(engine.profile.pools, hasLength(12), reason: 'round $round');
        expect(_poolIds(engine).toSet(), hasLength(12));
        expect(engine.profile.preservedScenePools, isEmpty);
        engine.selectPreset('preset-minimal');
        expect(_poolIds(engine), <String>[kFallbackPoolId]);
        expect(engine.profile.preservedScenePools, hasLength(11));
        // JSON round-trip keeps the stash and clones nothing.
        final RoutingProfile restored =
            RoutingProfile.fromJson(engine.profile.toJson());
        expect(restored.pools, hasLength(1));
        expect(restored.preservedScenePools, hasLength(11));
      }
    });

    test('self-built and modified rules retained, discard drops modified', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
      engine.addFlowClassPolicy(FlowClass(
        id: 'class-mine',
        name: '我的规则',
        domainSuffixes: const <String>['mine.example.com'],
      ));
      final FlowPolicy mine = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.name == '我的规则');
      expect(mine.sourceTemplateId, isNull);
      // Modify the AI template rule's conditions.
      engine.updateFlowClass('policy-ai',
          domainSuffixes: const <String>['ai.example.com']);
      final FlowPolicy ai = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-ai');
      expect(ai.sourceModified, isTrue);

      final SceneSwitchPreview preview =
          engine.previewSceneSwitch('preset-minimal')!;
      expect(preview.modifiedCount, 1);
      expect(preview.retainedModifiedCount, 1);
      expect(preview.retainedUserRuleCount, 1);
      expect(preview.cancelledCount, 13);

      engine.selectPreset('preset-minimal');
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          containsAll(<String>['policy-ai', mine.id]));
      expect(engine.profile.poolById('pool-rule-policy-ai'), isNotNull);
      expect(engine.profile.poolById('pool-rule-policy-dev'), isNull);

      // Discard choice: the modified AI rule is cancelled and
      // its dedicated pool dropped, the self-built rule stays.
      engine.selectPreset('preset-full');
      engine.selectPreset('preset-minimal',
          modifiedRules: ModifiedRulesChoice.discard);
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          isNot(contains('policy-ai')));
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          contains(mine.id));
      expect(engine.profile.poolById('pool-rule-policy-ai'), isNull);
      expect(engine.profile.preservedScenePools['pool-rule-policy-ai'], isNull);
      // Returning clones a fresh unmodified AI rule + pool.
      engine.selectPreset('preset-full');
      final FlowPolicy freshAi = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-ai');
      expect(freshAi.sourceModified, isFalse);
      expect(engine.profile.poolById('pool-rule-policy-ai'), isNotNull);
    });

    test('dedicated pool edit marks its rule; template pool edit does not', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
      // Template pool edit: marks nothing.
      engine.applyProfile(engine.profile.copyWith(
        preservedBuiltinPools: <String, ExitPool>{
          ...engine.profile.preservedBuiltinPools,
          kAiPoolId: engine.profile.preservedBuiltinPools[kAiPoolId]!
              .copyWith(nodeIds: const <String>['us1'], includeAll: false),
        },
      ));
      expect(
          engine.profile.policies
              .firstWhere((FlowPolicy p) => p.id == 'policy-ai')
              .sourceModified,
          isFalse);
      // showOnHome / priority-only edits do not count either.
      engine.upsertPool(
          _dedicated(engine, 'policy-dev').copyWith(showOnHome: false));
      engine.applyProfile(engine.profile.copyWith(
        policies: engine.profile.policies
            .map((FlowPolicy p) =>
                p.id == 'policy-dev' ? p.copyWith(priority: 999) : p)
            .toList(),
      ));
      expect(
          engine.profile.policies
              .firstWhere((FlowPolicy p) => p.id == 'policy-dev')
              .sourceModified,
          isFalse);
      // Dedicated pool member edit maps onto its rule.
      engine.upsertPool(_dedicated(engine, 'policy-ai')
          .copyWith(nodeIds: const <String>['us1'], includeAll: false));
      final FlowPolicy ai = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-ai');
      expect(ai.sourceModified, isTrue);
      expect(_dedicated(engine, 'policy-ai').sourceModified, isTrue);

      engine.selectPreset('preset-minimal');
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          contains('policy-ai'));
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          isNot(contains('policy-dev')));
      expect(
          engine
              .profile.preservedScenePools['pool-rule-policy-dev']?.showOnHome,
          isFalse);
    });

    test('stock unmarked rules count as user rules until re-stamped', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      // Legacy stock: a full wiring with no source marking.
      engine.applyProfile(fullProfile());
      expect(
          engine.profile.policies
              .every((FlowPolicy p) => p.sourceTemplateId == null),
          isTrue);
      final SceneSwitchPreview preview =
          engine.previewSceneSwitch('preset-minimal')!;
      expect(preview.cancelledCount, 0);
      expect(preview.modifiedCount, 0);
      expect(preview.retainedUserRuleCount, greaterThan(0));
      engine.selectPreset('preset-minimal');
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          contains('policy-ai'));
      // Re-applying the template stamps it; the next switch
      // cancels the unmodified rules.
      engine.selectPreset('preset-full');
      engine.selectPreset('preset-minimal');
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          isNot(contains('policy-ai')));
      expect(_poolIds(engine), <String>[kFallbackPoolId]);
    });

    test('applyUserScenario / subscription template modifiedRules choice', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
      engine.setPolicyEnabled('policy-ai', false);
      expect(
          engine.profile.policies
              .firstWhere((FlowPolicy p) => p.id == 'policy-ai')
              .sourceModified,
          isTrue);
      final RoutingProfile scene =
          minimalProfile().copyWith(id: 'user-scene-x', name: '我的场景');
      // Default keepAsUser merges the modified AI rule in.
      engine.applyUserScenario(scene);
      expect(engine.profile.id, 'user-scene-x');
      final FlowPolicy kept = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-ai');
      expect(kept.enabled, isFalse);
      expect(engine.profile.poolById('pool-rule-policy-ai'), isNotNull);
      // Discard applies the snapshot exactly.
      engine.applyUserScenario(scene,
          modifiedRules: ModifiedRulesChoice.discard);
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          isNot(contains('policy-ai')));

      engine.selectPreset('preset-full');
      engine.setPolicyEnabled('policy-ai', false);
      final SubscriptionTemplate template = SubscriptionTemplate(
        id: 'sub-template-x',
        subscriptionId: 'sub-x',
        name: '订阅模板',
        profile: minimalProfile().copyWith(id: 'sub-template-x', name: '订阅模板'),
      );
      final SceneSwitchPreview preview =
          engine.previewSubscriptionTemplateSwitch(template);
      expect(preview.modifiedCount, 1);
      expect(preview.retainedModifiedCount, 1);
      engine.applySubscriptionTemplate(template);
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          contains('policy-ai'));
      engine.applySubscriptionTemplate(template,
          modifiedRules: ModifiedRulesChoice.discard);
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          isNot(contains('policy-ai')));
    });

    test('chain edit dropping origin markers is healed by core diff', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
      // The proxy-chain editor rebuilds a fresh ExitPool and
      // drops origin/source markers; upsertPool must restore
      // provenance from the previous definition and mark the
      // owning rule modified.
      engine.upsertPool(ExitPool(
        id: 'pool-rule-policy-ai',
        name: 'AI 服务',
        nodeIds: const <String>['hk1', 'us1'],
        chainNodeIds: const <String>['hk1', 'us1'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'us1',
      ));
      final ExitPool pool = engine.profile.poolById('pool-rule-policy-ai')!;
      expect(pool.originRuleId, 'policy-ai');
      expect(pool.originPoolId, kAiPoolId);
      expect(pool.generatedByRule, isTrue);
      expect(pool.sourceTemplateId, 'preset-full');
      expect(pool.sourceModified, isTrue);
      expect(
          engine.profile.policies
              .firstWhere((FlowPolicy p) => p.id == 'policy-ai')
              .sourceModified,
          isTrue);
    });

    test('deleted template rule returns with its template (no tombstone)', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
      engine.deletePolicy('policy-ai');
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          isNot(contains('policy-ai')));
      engine.selectPreset('preset-minimal');
      engine.selectPreset('preset-full');
      expect(engine.profile.policies.map((FlowPolicy p) => p.id),
          contains('policy-ai'));
    });
  });
}
