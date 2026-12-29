/// Regression: switching built-in scenes left exit pools behind
/// that the target scene does not preset (customized purpose
/// pools rode into 极简， and 工作 kept 流媒体/游戏 pools whose
/// policies the scene disables). Built-in purpose pools must
/// follow the scene — removed when the scene does not preset
/// them, restored (with user edits) when a scene that presets
/// them returns — while self-made / region / imported / chain
/// pools always stay.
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
        'preset-streaming': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kGamePoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        // Streaming / entertainment / games off in 工作； the
        // communication policy stays on, so 社交池 stays with it.
        'preset-work': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kSocialPoolId,
          kDevPoolId
        ],
        'preset-game': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kGamePoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        'preset-recommended': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        'preset-global': <String>[kFallbackPoolId],
        'preset-direct': <String>[kFallbackPoolId],
      };
      for (final RoutingProfile scene in presetProfiles()) {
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
      engine.setPoolSelector(kAiPoolId,
          selectorType: SelectorType.manual, selectedNodeId: 'us1');
      engine.upsertPool(ExitPool(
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
      expect(_poolIds(engine),
          <String>[kFallbackPoolId, 'pool-1700000000000', 'pool-importedhash']);

      // Passing through another single-pool scene keeps the stash.
      engine.selectPreset('preset-global');
      expect(engine.profile.poolById(kAiPoolId), isNull);

      engine.selectPreset('preset-daily');
      final ExitPool ai = engine.profile.poolById(kAiPoolId)!;
      expect(ai.selectorType, SelectorType.manual);
      expect(ai.selectedNodeId, 'us1');
      expect(
          engine.profile.poolById(kStreamingPoolId)!.nodeIds, <String>['hk1']);
      // Pristine pools are recreated fresh.
      expect(engine.profile.poolById(kSocialPoolId)!.includeAll, isTrue);
    });

    test('work scene drops streaming/game pools, daily restores', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      engine.upsertPool(ExitPool(
        id: kStreamingPoolId,
        name: '流媒体池',
        nodeIds: const <String>['us1'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'us1',
      ));

      engine.selectPreset('preset-work');
      expect(_poolIds(engine),
          <String>[kFallbackPoolId, kAiPoolId, kSocialPoolId, kDevPoolId]);

      engine.selectPreset('preset-daily');
      expect(
          engine.profile.poolById(kStreamingPoolId)!.nodeIds, <String>['us1']);
      expect(engine.profile.poolById(kStreamingPoolId), isNotNull);
      expect(engine.profile.poolById(kGamePoolId), isNotNull);
    });

    test('enabling a disabled scene policy heals its purpose pool', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      engine.upsertPool(ExitPool(
        id: kGamePoolId,
        name: '游戏池',
        nodeIds: const <String>['hk1'],
      ));
      engine.selectPreset('preset-privacy');
      expect(engine.profile.poolById(kGamePoolId), isNull);

      engine.setPolicyEnabled('policy-games', true);
      expect(engine.profile.poolById(kGamePoolId)!.nodeIds, <String>['hk1']);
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
      engine.updatePolicy(custom.id, poolId: kAiPoolId);

      engine.selectPreset('preset-minimal');
      // The custom policy survives the switch, so its pool must too.
      expect(engine.profile.poolById(kAiPoolId), isNotNull);
      expect(
        engine.profile.policies
            .firstWhere((FlowPolicy p) => p.id == custom.id)
            .poolId,
        kAiPoolId,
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
      expect(
          restored.preservedBuiltinPools.containsKey(kSocialPoolId), isFalse);
    });
  });

  group('scene preview diff', () {
    test('reports purpose pools the target scene removes', () {
      final RoutingProfile daily = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-daily');
      final RoutingProfile work = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-work');
      final List<String> diff = profileDiffLines(daily, work);
      expect(
        diff.any((String l) =>
            l.contains('移除出口池') &&
            l.contains('流媒体池') &&
            l.contains('游戏池') &&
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
