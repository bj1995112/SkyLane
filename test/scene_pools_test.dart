/// Scene switching keeps user pools, purpose template pools
/// follow the scene: built-in scenes preset the AI / streaming /
/// game / social / dev template pools (include-all by default,
/// members editable) next to the catch-all Proxy pool. Under
/// the v2 one-rule-one-pool model a rule never binds a template
/// directly once applied: it binds its own dedicated pool
/// cloned from the template it picked (`generatedByRule` /
/// `originRuleId`, named after the rule), and template edits
/// only move the final exit and future clones. Switching scenes
/// merges self-made / region / imported pools and custom /
/// modified policies instead of dropping them, cancels
/// unmodified template rules the target does not contain
/// (dedicated pools stashed, restored as the same pool on
/// return), and purpose templates the target scene does not
/// preset leave the live list (customized definitions stashed
/// for their return). No switch re-clones a dedicated pool.
/// Legacy single-pool profiles split without changing routing:
/// the narrowed shared membership lands in each rule's
/// dedicated clone.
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

/// The dedicated pools a 日常/隐私/全功能 switch clones, one per
/// route rule, in policy order.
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

/// The one dedicated pool of rule [policyId]; `singleWhere`
/// fails the test if a switch ever clones a second one.
ExitPool _dedicated(RoutingProfile profile, String policyId) =>
    profile.pools.singleWhere(
        (ExitPool p) => p.generatedByRule && p.originRuleId == policyId);

/// Every purpose template definition (live only when live
/// wiring references it, otherwise stashed as a clone source)
/// is pristine: include-all, auto-selected, no inherited
/// members or pin.
void _expectTemplatePurposePools(RoutingProfile profile) {
  for (final ExitPool pool in <ExitPool>[
    ...profile.pools,
    ...profile.preservedBuiltinPools.values,
  ]) {
    if (!isBuiltinPoolId(pool.id) || pool.id == kFallbackPoolId) continue;
    expect(pool.includeAll, isTrue, reason: pool.id);
    expect(pool.selectorType, SelectorType.auto, reason: pool.id);
    expect(pool.selectedNodeId, isNull, reason: pool.id);
    expect(pool.nodeIds, isEmpty, reason: pool.id);
    expect(pool.excludedNodeIds, isEmpty, reason: pool.id);
  }
}

/// A pre-purpose-pool full wiring: every route policy on
/// the single shared pool, which the user had narrowed by hand.
RoutingProfile _legacyFull() {
  final RoutingProfile fresh = fullProfile();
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
        // Games ship disabled: no 游戏池 until the policy is on.
        'preset-privacy': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
        // 全功能模板： every policy on, every purpose pool.
        'preset-full': <String>[
          kFallbackPoolId,
          kAiPoolId,
          kStreamingPoolId,
          kGamePoolId,
          kSocialPoolId,
          kDevPoolId,
        ],
      };
      for (final RoutingProfile scene in <RoutingProfile>[
        fullProfile(),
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
      engine.selectPreset('preset-full');
      // Templates exited the live list: definitions live in the
      // stash as clone sources, edited there (the proxy page
      // template fold writes the stash, never revives them).
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(
          engine.poolMembers(engine.profile.preservedBuiltinPools[kAiPoolId]!),
          hasLength(3));
      engine.applyProfile(engine.profile.copyWith(
        preservedBuiltinPools: <String, ExitPool>{
          ...engine.profile.preservedBuiltinPools,
          kAiPoolId: ExitPool(
            id: kAiPoolId,
            name: 'AI池',
            regionFilter: const <String>['US'],
          ),
        },
      ));
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(
        engine
            .poolMembers(engine.profile.preservedBuiltinPools[kAiPoolId]!)
            .map((ProxyNode n) => n.id),
        <String>['us1'],
      );
      // Other templates are untouched.
      expect(
          engine.poolMembers(
              engine.profile.preservedBuiltinPools[kStreamingPoolId]!),
          hasLength(3));
    });
  });

  group('scene switch preserves user pools and bindings', () {
    test('self-made / region / imported / chain pools and bindings survive',
        () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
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
      // group, plus a custom policy on the self-made pool. Under
      // v2 picking a pool clones it into the rule's dedicated
      // pool, so the rule binds the clone (origin = the picked
      // pool) and the picked pool itself stays as a template.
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
      final ExitPool aiDedicated = _dedicated(engine.profile, 'policy-ai');
      expect(aiDedicated.id, 'pool-rule-policy-ai');
      expect(aiDedicated.originPoolId, 'region-pool-HK');
      expect(aiDedicated.nodeIds, <String>['hk1']);
      expect(aiDedicated.regionFilter, <String>['HK']);
      final ExitPool customDedicated = _dedicated(engine.profile, custom.id);
      expect(customDedicated.originPoolId, 'pool-1700000000000');
      expect(customDedicated.nodeIds, <String>['hk1']);

      engine.selectPreset('preset-privacy');
      expect(engine.profile.id, 'preset-privacy');
      for (final String id in <String>[
        'pool-1700000000000',
        'region-pool-HK',
        'pool-importedhash',
        'chain-1700000000000',
        kFallbackPoolId,
      ]) {
        expect(engine.profile.poolById(id), isNotNull, reason: id);
      }
      // Purpose templates are clone sources in the stash, not
      // live pools alongside the dedicated clones.
      for (final String id in <String>[kAiPoolId, kStreamingPoolId]) {
        expect(engine.profile.poolById(id), isNull, reason: id);
        expect(engine.profile.preservedBuiltinPools[id], isNotNull, reason: id);
      }
      // 隐私 ships the games policy disabled: no 游戏池 template,
      // but the games rule's dedicated pool stays with the rule.
      expect(engine.profile.poolById(kGamePoolId), isNull);
      expect(_dedicated(engine.profile, 'policy-games').id,
          'pool-rule-policy-games');
      expect(engine.profile.poolById('chain-1700000000000')!.chainNodeIds,
          <String>['hk1', 'us1']);
      expect(_policy(engine.profile, 'policy-ai').poolId, aiDedicated.id);
      final FlowPolicy streaming = _policy(engine.profile, 'policy-streaming');
      expect(streaming.poolId, 'pool-rule-policy-streaming');
      expect(_dedicated(engine.profile, 'policy-streaming').originPoolId,
          kStreamingPoolId);
      expect(streaming.chainPoolId, 'chain-1700000000000');
      expect(streaming.fallbackPoolId, 'pool-1700000000000');
      expect(engine.profile.finalPoolId, 'pool-importedhash');
      expect(engine.profile.finalDirect, isFalse);
      final FlowPolicy keptCustom = _policy(engine.profile, custom.id);
      expect(keptCustom.poolId, customDedicated.id);

      // Final-direct scene （全部直连）: user pools and bindings
      // still survive and the scene's direct catch-all wins
      // over the user final pool. The AI rule was rebound to
      // the region pool by the user, so it is a modified
      // template rule and is retained live (keepAsUser), not
      // stashed; unmodified template rules are cancelled and
      // their dedicated pools stashed out of the live list.
      engine.selectPreset('preset-direct');
      expect(engine.profile.finalDirect, isTrue);
      expect(engine.profile.preservedFinalPoolId, 'pool-importedhash');
      expect(engine.profile.poolById('region-pool-HK'), isNotNull);
      expect(_policy(engine.profile, 'policy-ai').sourceModified, isTrue);
      expect(_policy(engine.profile, 'policy-ai').poolId, aiDedicated.id);
      expect(engine.profile.poolById(aiDedicated.id), isNotNull);
      expect(engine.profile.poolById('pool-rule-policy-dev'), isNull);
      expect(engine.profile.preservedScenePools['pool-rule-policy-dev'],
          isNotNull);
      expect(_policy(engine.profile, custom.id).poolId, customDedicated.id);

      // Minimal: user pools + custom policy + modified template
      // rules survive; unmodified template rules are cancelled
      // and their dedicated pools stashed (not live, not shown).
      engine.selectPreset('preset-minimal');
      expect(engine.profile.poolById('region-pool-HK'), isNotNull);
      expect(engine.profile.poolById('pool-importedhash'), isNotNull);
      expect(_policy(engine.profile, custom.id).poolId, customDedicated.id);
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(engine.profile.poolById(kDevPoolId), isNull);
      expect(_policy(engine.profile, 'policy-ai').poolId, aiDedicated.id);
      expect(engine.profile.finalPoolId, 'pool-importedhash');
      expect(engine.profile.preservedFinalPoolId, isNull);
      final RoutingProfile restored =
          RoutingProfile.fromJson(engine.profile.toJson());
      expect(_policy(restored, 'policy-ai').poolId, aiDedicated.id);
      expect(restored.preservedScenePools.keys,
          engine.profile.preservedScenePools.keys);
      // JSON round-trip clones nothing either.
      expect(restored.pools.length, engine.profile.pools.length);

      engine.selectPreset('preset-daily');
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(
          engine.profile.preservedBuiltinPools[kAiPoolId]!.includeAll, isTrue);
      expect(_policy(engine.profile, 'policy-ai').poolId, aiDedicated.id);
      expect(_dedicated(engine.profile, 'policy-ai').originPoolId,
          'region-pool-HK');
      expect(engine.profile.finalPoolId, 'pool-importedhash');
      // 11 scene rules + the custom rule, one dedicated pool
      // each, and no duplicate pool ids after four switches.
      final List<ExitPool> dedicated = engine.profile.pools
          .where((ExitPool p) => p.generatedByRule)
          .toList();
      expect(dedicated, hasLength(12));
      expect(
          dedicated.map((ExitPool p) => p.originRuleId).toSet(), hasLength(12));
      expect(engine.profile.pools.map((ExitPool p) => p.id).toSet(),
          hasLength(engine.profile.pools.length));
    });

    test('customized purpose pool is stashed in single-pool scenes', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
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

      engine.selectPreset('preset-daily');
      // Back in a multi-pool scene the customized template is
      // still a stashed clone source (not a live pool next to
      // the dedicated clones), definition intact.
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(engine.profile.preservedBuiltinPools[kAiPoolId]!.nodeIds,
          <String>['us1']);
      expect(engine.profile.preservedBuiltinPools[kAiPoolId]!.selectedNodeId,
          'us1');
      expect(engine.profile.poolById(kSocialPoolId), isNull);
      expect(engine.profile.preservedBuiltinPools[kSocialPoolId]!.includeAll,
          isTrue);
    });

    test('custom rule-set policy and its set survive a scene switch', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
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
      // applyProfile already migrated the template binding into
      // the rule's dedicated clone of AI池.
      final ExitPool customDedicated =
          _dedicated(engine.profile, 'pol-custom-1');
      expect(customDedicated.id, 'pool-rule-pol-custom-1');
      expect(customDedicated.originPoolId, kAiPoolId);
      expect(
          _policy(engine.profile, 'pol-custom-1').poolId, customDedicated.id);

      engine.selectPreset('preset-minimal');
      expect(
          _policy(engine.profile, 'pol-custom-1').poolId, customDedicated.id);
      // The dedicated pool the preserved policy references is
      // kept; the pristine AI池 template is not.
      expect(engine.profile.poolById(customDedicated.id), isNotNull);
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(
        engine.profile.ruleSets.map((RuleSetRef r) => r.tag),
        contains('custom-mine'),
      );
    });

    test('user scene applies exactly as saved', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-full');
      final RoutingProfile saved = engine.profile.clone().copyWith(
            id: 'user-scene-1',
            name: '家里',
          );
      engine.upsertPool(ExitPool(
          id: 'pool-later', name: '后来建的池', nodeIds: const <String>['hk1']));
      // Later edits must not leak into the snapshot: a manual pin
      // on the shared pool (which also pins its bound policies)
      engine.setPoolSelector(kFallbackPoolId,
          selectorType: SelectorType.manual, selectedNodeId: 'hk1');
      engine.applyUserScenario(saved);
      expect(engine.profile.id, 'user-scene-1');
      expect(engine.profile.poolById('pool-later'), isNull);
      final ExitPool fallback = engine.profile.poolById(kFallbackPoolId)!;
      expect(fallback.selectorType, SelectorType.auto);
      expect(fallback.selectedNodeId, isNull);
      expect(_policy(engine.profile, 'policy-mail').selectorType,
          SelectorType.auto);
      expect(_policy(engine.profile, 'policy-mail').selectedNodeId, isNull);
    });

    test('direct single-node pin carries across scenes, pool retained', () {
      // Under v2 a rule-level manual pick is a direct single-node
      // pin, not a pool mode: it routes straight to the node and
      // poolId only retains the dedicated pool to rebind when
      // switching back to a pool mode. The pin therefore carries
      // across scenes with that retained pool.
      final EngineController same = _engine();
      addTearDown(same.dispose);
      same.selectPreset('preset-daily');
      same.applyProfile(same.profile.copyWith(
        policies: same.profile.policies
            .map((FlowPolicy p) => p.id == 'policy-ai'
                ? p.copyWith(
                    selectorType: SelectorType.manual, selectedNodeId: 'us1')
                : p)
            .toList(),
      ));
      expect(_policy(same.profile, 'policy-ai').poolId, 'pool-rule-policy-ai');
      same.selectPreset('preset-privacy');
      expect(_policy(same.profile, 'policy-ai').poolId, 'pool-rule-policy-ai');
      expect(
          _policy(same.profile, 'policy-ai').selectorType, SelectorType.manual);
      expect(_policy(same.profile, 'policy-ai').selectedNodeId, 'us1');
      expect(_dedicated(same.profile, 'policy-ai').id, 'pool-rule-policy-ai');

      // The pin was stored over the catch-all template (no
      // dedicated pool retained in poolId): the pin is a user
      // modification, so the rule is retained, and its
      // existing dedicated pool rebinds as the retained
      // reference for the switch back to a pool mode, kept
      // exactly once, not re-cloned.
      final EngineController moved = _engine();
      addTearDown(moved.dispose);
      moved.selectPreset('preset-daily');
      moved.applyProfile(moved.profile.copyWith(
        policies: moved.profile.policies
            .map((FlowPolicy p) => p.id == 'policy-ai'
                ? p.copyWith(
                    poolId: kFallbackPoolId,
                    selectorType: SelectorType.manual,
                    selectedNodeId: 'us1')
                : p)
            .toList(),
      ));
      moved.selectPreset('preset-privacy');
      // The retained dedicated pool rebinds as the pin's
      // retention reference (same pool, never re-cloned).
      expect(_policy(moved.profile, 'policy-ai').poolId, 'pool-rule-policy-ai');
      expect(_policy(moved.profile, 'policy-ai').selectorType,
          SelectorType.manual);
      expect(_policy(moved.profile, 'policy-ai').selectedNodeId, 'us1');
      expect(_dedicated(moved.profile, 'policy-ai').id, 'pool-rule-policy-ai');
    });
  });

  group('single-pool scenes do not pollute purpose pools', () {
    test('minimal manual pin -> daily: only the catch-all is manual', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      expect(engine.profile.id, 'preset-minimal');
      // Narrow + pin the only pool 极简 has.
      engine.upsertPool(ExitPool(
        id: kFallbackPoolId,
        name: 'Proxy',
        nodeIds: const <String>['hk1'],
        selectorType: SelectorType.manual,
        selectedNodeId: 'hk1',
      ));
      engine.selectPreset('preset-daily');
      final ExitPool fallback = engine.profile.poolById(kFallbackPoolId)!;
      expect(fallback.selectorType, SelectorType.manual);
      expect(fallback.selectedNodeId, 'hk1');
      expect(fallback.nodeIds, <String>['hk1']);
      // New purpose pools are template defaults, not copies of
      // the catch-all's members / mode / pin.
      _expectTemplatePurposePools(engine.profile);
      expect(
        engine.profile.policies
            .every((FlowPolicy p) => p.selectorType == SelectorType.auto),
        isTrue,
      );
      expect(
        engine.profile.policies
            .every((FlowPolicy p) => p.selectedNodeId == null),
        isTrue,
      );
    });

    test('global / direct manual pin -> daily keeps template pools', () {
      for (final String single in <String>[
        'preset-minimal',
        'preset-global',
        'preset-direct',
      ]) {
        final EngineController engine = _engine();
        engine.selectPreset(single);
        engine.setPoolSelector(kFallbackPoolId,
            selectorType: SelectorType.manual, selectedNodeId: 'us1');
        engine.selectPreset('preset-daily');
        final ExitPool fallback = engine.profile.poolById(kFallbackPoolId)!;
        expect(fallback.selectorType, SelectorType.manual, reason: single);
        expect(fallback.selectedNodeId, 'us1', reason: single);
        _expectTemplatePurposePools(engine.profile);
        // No policy inherits the catch-all pin.
        final FlowPolicy games = _policy(engine.profile, 'policy-games');
        expect(games.selectorType, SelectorType.auto, reason: single);
        expect(games.selectedNodeId, isNull, reason: single);
        expect(
          engine.profile.policies
              .any((FlowPolicy p) => p.selectorType == SelectorType.manual),
          isFalse,
          reason: single,
        );
        engine.dispose();
      }
    });

    test('round trips through single-pool scenes do not drift', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.setPoolSelector(kFallbackPoolId,
          selectorType: SelectorType.manual, selectedNodeId: 'hk1');
      List<String>? dailyPoolIds;
      for (int round = 0; round < 2; round++) {
        engine.selectPreset('preset-daily');
        _expectTemplatePurposePools(engine.profile);
        expect(engine.profile.poolById(kFallbackPoolId)!.selectedNodeId, 'hk1');
        // The live pool set is identical every round: fallback +
        // 11 dedicated (templates stashed as clone sources), no
        // clone accumulation.
        final List<String> ids =
            engine.profile.pools.map((ExitPool p) => p.id).toList();
        expect(ids.toSet(), hasLength(12));
        expect(engine.profile.preservedBuiltinPools, hasLength(5));
        dailyPoolIds ??= ids;
        expect(ids.toSet(), dailyPoolIds.toSet());
        // In 极简 the unmodified template rules are cancelled:
        // only the catch-all stays live, dedicated pools are
        // stashed (not shown, not probed) for the return trip,
        // and nothing accumulates across the round trip.
        engine.selectPreset('preset-minimal');
        expect(engine.profile.pools.map((ExitPool p) => p.id).toList(),
            <String>[kFallbackPoolId]);
        expect(engine.profile.preservedScenePools.keys.toSet(),
            _dedicatedPoolIds.toSet());
        expect(engine.profile.policies.map((FlowPolicy p) => p.id).toList(),
            <String>['policy-private', 'policy-ads', 'policy-cn']);
        expect(engine.profile.preservedBuiltinPools, hasLength(5));
        expect(engine.profile.poolById(kFallbackPoolId)!.selectorType,
            SelectorType.manual);
      }
      // A purpose template the user then edits on purpose is
      // stashed and restored as-is; the rest stay template
      // defaults, and the AI rule's dedicated pool is untouched
      // by the template edit.
      engine.selectPreset('preset-daily');
      engine.applyProfile(engine.profile.copyWith(
        preservedBuiltinPools: <String, ExitPool>{
          ...engine.profile.preservedBuiltinPools,
          kAiPoolId: engine.profile.preservedBuiltinPools[kAiPoolId]!.copyWith(
              selectorType: SelectorType.manual, selectedNodeId: 'us1'),
        },
      ));
      engine.selectPreset('preset-minimal');
      engine.selectPreset('preset-daily');
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(engine.profile.preservedBuiltinPools[kAiPoolId]!.selectorType,
          SelectorType.manual);
      expect(engine.profile.preservedBuiltinPools[kAiPoolId]!.selectedNodeId,
          'us1');
      expect(_dedicated(engine.profile, 'policy-ai').selectorType,
          SelectorType.auto);
      expect(_dedicated(engine.profile, 'policy-ai').selectedNodeId, isNull);
      expect(engine.profile.pools, hasLength(12));
      for (final String id in <String>[
        kStreamingPoolId,
        kGamePoolId,
        kSocialPoolId,
        kDevPoolId,
      ]) {
        final ExitPool pool = engine.profile.preservedBuiltinPools[id]!;
        expect(pool.selectorType, SelectorType.auto, reason: id);
        expect(pool.selectedNodeId, isNull, reason: id);
        expect(pool.includeAll, isTrue, reason: id);
      }
    });

    test('already-customized purpose pools are not silently reset', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      engine.selectPreset('preset-daily');
      // Simulate stock polluted by the old inheritance (or pools
      // the user pinned deliberately): switching scenes must not
      // quietly rewrite them back to template defaults.
      engine.applyProfile(engine.profile.copyWith(
        pools: engine.profile.pools
            .map((ExitPool pool) => pool.id == kFallbackPoolId
                ? pool
                : pool.copyWith(
                    selectorType: SelectorType.manual, selectedNodeId: 'hk1'))
            .toList(),
        preservedBuiltinPools: <String, ExitPool>{
          for (final MapEntry<String, ExitPool> e
              in engine.profile.preservedBuiltinPools.entries)
            e.key: e.value.copyWith(
                selectorType: SelectorType.manual, selectedNodeId: 'hk1'),
        },
      ));
      engine.selectPreset('preset-minimal');
      engine.selectPreset('preset-daily');
      for (final String id in <String>[
        kAiPoolId,
        kStreamingPoolId,
        kGamePoolId,
        kSocialPoolId,
        kDevPoolId,
      ]) {
        expect(engine.profile.poolById(id), isNull, reason: id);
        expect(engine.profile.preservedBuiltinPools[id]!.selectorType,
            SelectorType.manual,
            reason: id);
        expect(engine.profile.preservedBuiltinPools[id]!.selectedNodeId, 'hk1',
            reason: id);
      }
    });
  });

  group('legacy single-pool compatibility', () {
    test('migration splits the shared pool without changing routing', () {
      final RoutingProfile migrated = migrateLegacyProfile(_legacyFull());
      // 全功能 ships every policy enabled, so the split gains
      // every purpose pool, 游戏池 included.
      for (final String id in <String>[
        kAiPoolId,
        kStreamingPoolId,
        kGamePoolId,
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
      final RoutingProfile fresh = fullProfile();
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

    test('switching from a legacy wiring: dedicated clones inherit membership',
        () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      // applyProfile runs the v2 migration: every legacy rule
      // bound to the narrowed shared pool is rebound to its own
      // dedicated clone of it, membership and exclusions intact.
      engine.applyProfile(_legacyFull());
      engine.selectPreset('preset-daily');
      final ExitPool aiDedicated = _dedicated(engine.profile, 'policy-ai');
      expect(aiDedicated.nodeIds, <String>['hk1', 'jp1']);
      expect(aiDedicated.excludedNodeIds, <String>['jp1']);
      expect(aiDedicated.includeAll, isFalse);
      expect(aiDedicated.originPoolId, kFallbackPoolId);
      expect(aiDedicated.name, 'AI 服务');
      expect(_policy(engine.profile, 'policy-ai').poolId, aiDedicated.id);
      // The AI池 template the scene presets is a fresh stashed
      // clone source, not the inheriting pool — inheritance
      // lives in the clone.
      expect(engine.profile.poolById(kAiPoolId), isNull);
      final ExitPool aiTemplate =
          engine.profile.preservedBuiltinPools[kAiPoolId]!;
      expect(aiTemplate.includeAll, isTrue);
      expect(aiTemplate.nodeIds, isEmpty);
      // A binding to the user's own pool clones that pool too;
      // the original stays as its template.
      final ExitPool socialDedicated =
          _dedicated(engine.profile, 'policy-social');
      expect(socialDedicated.originPoolId, 'pool-mine');
      expect(socialDedicated.nodeIds, <String>['us1']);
      expect(
          _policy(engine.profile, 'policy-social').poolId, socialDedicated.id);
      expect(engine.profile.poolById('pool-mine'), isNotNull);
      // Live: fallback + pool-mine + 11 dedicated; the 5 purpose
      // templates are stashed clone sources, no duplicates.
      expect(engine.profile.pools, hasLength(13));
      expect(engine.profile.pools.map((ExitPool p) => p.id).toSet(),
          hasLength(13));
      expect(engine.profile.preservedBuiltinPools, hasLength(5));
    });

    test('only policies still on the catch-all inherit on switch', () {
      final EngineController engine = _engine();
      addTearDown(engine.dispose);
      final RoutingProfile daily = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-daily');
      // Mixed wiring: only the AI policy still rides the shared
      // pool (true legacy evidence for the AI rule); the other
      // preset policies already name their purpose templates,
      // whose definitions are simply missing. setProfile clones
      // through JSON, so the v2 migration already split the AI
      // rule onto its dedicated clone of the shared pool; the
      // dangling template bindings pass through unmigrated.
      engine.setProfile(daily.copyWith(
        pools: <ExitPool>[
          ExitPool(
            id: kFallbackPoolId,
            name: 'Proxy',
            nodeIds: const <String>['hk1', 'jp1'],
            excludedNodeIds: const <String>['jp1'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'hk1',
          ),
        ],
        policies: daily.policies
            .map((FlowPolicy p) => p.id == 'policy-ai'
                ? p.copyWith(
                    poolId: kFallbackPoolId,
                    selectorType: SelectorType.manual,
                    selectedNodeId: 'hk1')
                : p)
            .toList(),
      ));
      engine.selectPreset('preset-privacy');
      // Only the evidence rule inherited: its dedicated clone
      // carries the shared pool's membership, exclusions and
      // manual pick; the rule itself normalises to the inert
      // pool-bound shape (mode/pin live on the pool).
      final ExitPool aiDedicated = _dedicated(engine.profile, 'policy-ai');
      expect(aiDedicated.nodeIds, <String>['hk1', 'jp1']);
      expect(aiDedicated.excludedNodeIds, <String>['jp1']);
      expect(aiDedicated.selectorType, SelectorType.manual);
      expect(aiDedicated.selectedNodeId, 'hk1');
      expect(aiDedicated.originPoolId, kFallbackPoolId);
      expect(_policy(engine.profile, 'policy-ai').poolId, aiDedicated.id);
      expect(
          _policy(engine.profile, 'policy-ai').selectorType, SelectorType.auto);
      expect(_policy(engine.profile, 'policy-ai').selectedNodeId, isNull);
      // The AI池 template is fresh (stashed clone source) —
      // inheritance is in the clone.
      expect(engine.profile.poolById(kAiPoolId), isNull);
      final ExitPool aiTemplate =
          engine.profile.preservedBuiltinPools[kAiPoolId]!;
      expect(aiTemplate.includeAll, isTrue);
      expect(aiTemplate.nodeIds, isEmpty);
      expect(_policy(engine.profile, 'policy-streaming').selectorType,
          SelectorType.auto);
      // Rules that already named their templates clone fresh
      // template defaults, never the catch-all's pin / members.
      for (final (String templateId, String policyId) in <(String, String)>[
        (kStreamingPoolId, 'policy-streaming'),
        (kSocialPoolId, 'policy-social'),
        (kDevPoolId, 'policy-dev'),
      ]) {
        expect(engine.profile.poolById(templateId), isNull, reason: templateId);
        final ExitPool template =
            engine.profile.preservedBuiltinPools[templateId]!;
        expect(template.includeAll, isTrue, reason: templateId);
        expect(template.selectorType, SelectorType.auto, reason: templateId);
        expect(template.selectedNodeId, isNull, reason: templateId);
        expect(template.nodeIds, isEmpty, reason: templateId);
        final ExitPool dedicated = _dedicated(engine.profile, policyId);
        expect(dedicated.originPoolId, templateId, reason: policyId);
        expect(dedicated.includeAll, isTrue, reason: policyId);
        expect(dedicated.selectorType, SelectorType.auto, reason: policyId);
        expect(dedicated.selectedNodeId, isNull, reason: policyId);
        expect(dedicated.nodeIds, isEmpty, reason: policyId);
        expect(_policy(engine.profile, policyId).poolId, dedicated.id,
            reason: policyId);
      }
    });

    test('migration inherits only for policies still on the catch-all', () {
      final RoutingProfile daily = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-daily');
      ExitPool narrowedFallback() => ExitPool(
            id: kFallbackPoolId,
            name: 'Proxy',
            nodeIds: const <String>['hk1'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'hk1',
          );
      // New-format bindings, pools missing: heal template
      // defaults, never the catch-all's pin / members.
      final RoutingProfile dangling =
          migrateLegacyProfile(daily.copyWith(pools: <ExitPool>[
        narrowedFallback(),
      ]));
      _expectTemplatePurposePools(dangling);
      // Mixed: the AI policy still on the catch-all is legacy
      // evidence for the AI pool alone; it rebinds and inherits,
      // the rest heal as template defaults.
      final RoutingProfile mixed = migrateLegacyProfile(daily.copyWith(
        pools: <ExitPool>[narrowedFallback()],
        policies: daily.policies
            .map((FlowPolicy p) =>
                p.id == 'policy-ai' ? p.copyWith(poolId: kFallbackPoolId) : p)
            .toList(),
      ));
      expect(_policy(mixed, 'policy-ai').poolId, kAiPoolId);
      expect(mixed.poolById(kAiPoolId)!.selectorType, SelectorType.manual);
      expect(mixed.poolById(kAiPoolId)!.selectedNodeId, 'hk1');
      expect(mixed.poolById(kAiPoolId)!.nodeIds, <String>['hk1']);
      for (final String id in <String>[
        kStreamingPoolId,
        kGamePoolId,
        kSocialPoolId,
        kDevPoolId,
      ]) {
        final ExitPool pool = mixed.poolById(id)!;
        expect(pool.includeAll, isTrue, reason: id);
        expect(pool.selectorType, SelectorType.auto, reason: id);
        expect(pool.selectedNodeId, isNull, reason: id);
      }
    });

    test('old JSON round-trips and migrates', () {
      final Map<String, dynamic> json = _legacyFull().toJson();
      // fromJson runs the v2 dedicated-pool migration on load:
      // the 2 stored pools (shared catch-all + pool-mine) stay as
      // templates and each of the 11 route rules gains its own
      // dedicated clone of the pool it bound.
      final RoutingProfile restored = RoutingProfile.fromJson(json);
      expect(restored.pools, hasLength(13));
      expect(
        restored.pools.where((ExitPool p) => p.generatedByRule),
        hasLength(11),
      );
      final ExitPool gamesDedicated = _dedicated(restored, 'policy-games');
      expect(gamesDedicated.nodeIds, <String>['hk1', 'jp1']);
      expect(gamesDedicated.excludedNodeIds, <String>['jp1']);
      expect(gamesDedicated.originPoolId, kFallbackPoolId);
      expect(gamesDedicated.name, '游戏');
      expect(_policy(restored, 'policy-games').poolId, gamesDedicated.id);
      expect(_dedicated(restored, 'policy-social').originPoolId, 'pool-mine');

      // The scene-template migration then only adds the missing
      // purpose templates (fresh, stashed as clone sources);
      // bindings stay on the clones, live list unchanged.
      final RoutingProfile migrated = migrateLegacyProfile(restored);
      expect(migrated.pools, hasLength(13));
      expect(migrated.poolById(kGamePoolId), isNull);
      expect(migrated.preservedBuiltinPools, hasLength(5));
      expect(migrated.preservedBuiltinPools[kGamePoolId]!.includeAll, isTrue);
      expect(migrated.preservedBuiltinPools[kGamePoolId]!.nodeIds, isEmpty);
      expect(_policy(migrated, 'policy-games').poolId, gamesDedicated.id);
      expect(
          _dedicated(migrated, 'policy-games').nodeIds, <String>['hk1', 'jp1']);

      // Idempotent both ways: re-migrating and a JSON round-trip
      // clone nothing new.
      expect(migrateLegacyProfile(migrated).pools, hasLength(13));
      final RoutingProfile roundTripped =
          RoutingProfile.fromJson(migrated.toJson());
      expect(roundTripped.pools, hasLength(13));
      expect(roundTripped.preservedBuiltinPools, hasLength(5));
      expect(
        roundTripped.pools.where((ExitPool p) => p.generatedByRule),
        hasLength(11),
      );
      expect(_policy(roundTripped, 'policy-games').poolId, gamesDedicated.id);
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
      final List<String> legacyDiff = profileDiffLines(_legacyFull(), daily);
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
