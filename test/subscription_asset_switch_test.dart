// Subscription rules/groups on template switches: source
// marking, retain / stash / clear, referenced-group handling,
// stock backfill, switch undo and copy classification.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/widgets/scene_switch_residue.dart';

import 'temp_dir_cleanup.dart';

FlowPolicy _subRule(String id, String name, String poolId,
        {bool shared = false}) =>
    FlowPolicy(
      id: id,
      name: name,
      flowClass: FlowClass(
        id: 'class-$id',
        name: name,
        domainSuffixes: <String>['$id.example.com'],
      ),
      poolId: poolId,
      sharedExit: shared,
      sourceSubscriptionId: 'sub1',
    );

ExitPool _dedicated(String id, String name, String ruleId) => ExitPool(
      id: id,
      name: name,
      includeAll: true,
      originRuleId: ruleId,
      generatedByRule: true,
    );

/// Applied subscription scheme: two subscription rules (one
/// on its dedicated pool, one sharing the subscription
/// group), an unreferenced subscription group, a self-built
/// rule whose fallback is the subscription group, and a
/// template rule.
RoutingProfile _subscriptionProfile() => RoutingProfile(
      id: 'sub-template-sub1',
      name: '机场方案',
      policies: <FlowPolicy>[
        _subRule('imported-policy-aaa', '订阅规则甲', 'pool-rule-aaa'),
        _subRule('imported-policy-bbb', '订阅规则乙', 'pool-sub-group',
            shared: true),
        FlowPolicy(
          id: 'pol-mine',
          name: '我的规则',
          flowClass: FlowClass(
            id: 'class-mine',
            name: '我的规则',
            domainSuffixes: const <String>['mine.example.com'],
          ),
          poolId: 'pool-rule-mine',
          fallbackPoolId: 'pool-sub-group',
        ),
        FlowPolicy(
          id: 'policy-ai',
          name: 'AI 服务',
          flowClass: FlowClass(id: 'class-ai', name: 'AI'),
          poolId: 'pool-rule-ai',
          sourceTemplateId: 'preset-daily',
        ),
      ],
      pools: <ExitPool>[
        ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
        _dedicated('pool-rule-aaa', '订阅规则甲', 'imported-policy-aaa'),
        ExitPool(
          id: 'pool-sub-group',
          name: '订阅分组',
          includeAll: true,
          sourceSubscriptionId: 'sub1',
        ),
        ExitPool(
          id: 'pool-sub-unused',
          name: '订阅闲置分组',
          includeAll: true,
          sourceSubscriptionId: 'sub1',
        ),
        _dedicated('pool-rule-mine', '我的规则', 'pol-mine'),
        _dedicated('pool-rule-ai', 'AI 服务', 'policy-ai')
            .copyWith(sourceTemplateId: 'preset-daily'),
      ],
      finalPoolId: 'pool-proxy',
    );

EngineController _engine() {
  final EngineController engine = EngineController(app: AppController());
  engine.applyProfile(_subscriptionProfile());
  return engine;
}

SubscriptionTemplate _template() => SubscriptionTemplate(
      id: 'sub-template-sub1',
      subscriptionId: 'sub1',
      name: '机场方案',
      profile: _subscriptionProfile(),
      baseProfile: _subscriptionProfile(),
    );

bool _live(EngineController engine, String policyId) =>
    engine.profile.policies.any((FlowPolicy p) => p.id == policyId);

void main() {
  test('import stamps subscription rules and groups', () {
    final ParseResult result = parseSubscription('''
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
    proxies: [HK 01]
rules:
  - DOMAIN-SUFFIX,openai.com,Proxy
  - MATCH,Proxy
''');
    final ImportOutcome outcome = applyImportMode(
      result,
      ImportMode.nodesAndPolicies,
      sourceSubscriptionId: 'sub1',
    );
    expect(outcome.profile.policies, isNotEmpty);
    expect(
      outcome.profile.policies
          .every((FlowPolicy p) => p.sourceSubscriptionId == 'sub1'),
      isTrue,
    );
    expect(
      outcome.profile.pools
          .where((ExitPool p) => !p.isDedicatedPool)
          .every((ExitPool p) => p.sourceSubscriptionId == 'sub1'),
      isTrue,
    );
    // JSON round-trip keeps the marker.
    final RoutingProfile restored =
        RoutingProfile.fromJson(outcome.profile.toJson());
    expect(
        restored.subscriptionRuleCount, outcome.profile.subscriptionRuleCount);
  });

  test('retain: subscription assets stay live and marked', () {
    final EngineController engine = _engine();
    expect(engine.subscriptionAssetChoice, SubscriptionAssetChoice.retain,
        reason: 'retain is the default preselect');
    final SceneSwitchPreview preview = engine.previewSceneSwitch(
      'preset-minimal',
      subscriptionAssets: SubscriptionAssetChoice.retain,
    )!;
    expect(preview.subscriptionRetainedCount, 2);
    expect(preview.subscriptionStashedCount, 0);
    expect(
      engine.selectPreset('preset-minimal',
          subscriptionAssets: SubscriptionAssetChoice.retain),
      isTrue,
    );
    expect(_live(engine, 'imported-policy-aaa'), isTrue);
    expect(_live(engine, 'imported-policy-bbb'), isTrue);
    expect(_live(engine, 'pol-mine'), isTrue);
    expect(engine.profile.poolById('pool-sub-group')?.sourceSubscriptionId,
        'sub1');
    expect(engine.profile.preservedSubscriptionPolicies, isEmpty);
  });

  test('stash: put away, referenced group stays, template restores', () {
    final EngineController engine = _engine();
    expect(
      engine.selectPreset('preset-minimal',
          subscriptionAssets: SubscriptionAssetChoice.stash),
      isTrue,
    );
    expect(engine.subscriptionAssetChoice, SubscriptionAssetChoice.stash,
        reason: 'the pick is remembered as the next preselect');
    expect(_live(engine, 'imported-policy-aaa'), isFalse);
    expect(_live(engine, 'imported-policy-bbb'), isFalse);
    expect(_live(engine, 'pol-mine'), isTrue,
        reason: 'self-built rules are unaffected');
    // Stashed assets are still subscription assets.
    expect(engine.profile.subscriptionRuleCount, 2);
    expect(engine.profile.preservedSubscriptionPolicies, hasLength(2));
    expect(engine.profile.poolById('pool-rule-aaa'), isNull);
    expect(
        engine.profile.preservedSubscriptionPools.containsKey('pool-rule-aaa'),
        isTrue);
    // The group a self-built rule references stays live.
    expect(engine.profile.poolById('pool-sub-group'), isNotNull);
    expect(engine.profile.poolById('pool-sub-group')?.sourceSubscriptionId,
        'sub1');
    // The unreferenced group stashes with the rules.
    expect(engine.profile.poolById('pool-sub-unused'), isNull);
    expect(
        engine.profile.preservedSubscriptionPools
            .containsKey('pool-sub-unused'),
        isTrue);
    // Stash state survives JSON (restart).
    final RoutingProfile restored =
        RoutingProfile.fromJson(engine.profile.toJson());
    expect(restored.preservedSubscriptionPolicies, hasLength(2));
    expect(restored.subscriptionRuleCount, 2);

    // Switching back to the subscription template restores
    // automatically, even with stash remembered.
    engine.applySubscriptionTemplate(_template());
    expect(_live(engine, 'imported-policy-aaa'), isTrue);
    expect(_live(engine, 'imported-policy-bbb'), isTrue);
    expect(engine.profile.preservedSubscriptionPolicies, isEmpty);
    expect(engine.profile.poolById('pool-rule-aaa'), isNotNull);
  });

  test('clear: only on apply, referenced group becomes self-built, undoable',
      () {
    final EngineController engine = _engine();
    // Previewing a clear changes nothing.
    engine.previewSceneSwitch('preset-minimal',
        subscriptionAssets: SubscriptionAssetChoice.clear);
    expect(_live(engine, 'imported-policy-aaa'), isTrue);

    expect(
      engine.selectPreset('preset-minimal',
          subscriptionAssets: SubscriptionAssetChoice.clear),
      isTrue,
    );
    expect(engine.subscriptionAssetChoice, SubscriptionAssetChoice.retain,
        reason: 'clear is never the remembered preselect');
    expect(_live(engine, 'imported-policy-aaa'), isFalse);
    expect(engine.profile.subscriptionRuleCount, 0);
    expect(engine.profile.preservedSubscriptionPolicies, isEmpty);
    expect(engine.profile.poolById('pool-sub-unused'), isNull);
    expect(engine.profile.poolById('pool-rule-aaa'), isNull);
    // Referenced by the self-built rule: converted, not deleted.
    final ExitPool? group = engine.profile.poolById('pool-sub-group');
    expect(group, isNotNull);
    expect(group!.sourceSubscriptionId, isNull);
    expect(_live(engine, 'pol-mine'), isTrue);

    // The switch undo bar restores the cleared assets whole.
    final int token = engine.switchUndoToken;
    expect(engine.undoLastTemplateSwitch(token), isTrue);
    expect(engine.profile.name, '机场方案');
    expect(_live(engine, 'imported-policy-aaa'), isTrue);
    expect(engine.profile.poolById('pool-sub-group')?.sourceSubscriptionId,
        'sub1');
    expect(engine.undoLastTemplateSwitch(token), isFalse,
        reason: 'one-shot: a stale bar cannot restore twice');
  });

  test('undo restores the complete pre-switch profile', () {
    final EngineController engine = _engine();
    engine.selectPreset('preset-minimal',
        subscriptionAssets: SubscriptionAssetChoice.stash);
    final int token = engine.switchUndoToken;
    expect(engine.profile.name, '极简');
    expect(engine.undoLastTemplateSwitch(token), isTrue);
    expect(engine.profile.id, 'sub-template-sub1');
    expect(engine.profile.name, '机场方案');
    expect(_live(engine, 'imported-policy-aaa'), isTrue);
    expect(engine.profile.preservedSubscriptionPolicies, isEmpty);
  });

  test('copy: duplicate and save-as are self-built, original keeps marking',
      () {
    final EngineController engine = _engine();
    final FlowPolicy copy = engine.duplicatePolicy('imported-policy-aaa')!;
    expect(copy.isSelfBuiltRule, isTrue);
    expect(
      engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'imported-policy-aaa')
          .isSubscriptionSourced,
      isTrue,
    );
    final FlowPolicy templateCopy = engine.duplicatePolicy('policy-ai')!;
    expect(templateCopy.isSelfBuiltRule, isTrue);
    expect(
      engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-ai')
          .isTemplateSourced,
      isTrue,
    );

    // Save-as new template strips the copy, not the active
    // subscription scheme.
    final RoutingProfile saved = engine.saveCurrentAsScenario('我的模板')!;
    expect(
      saved.policies.every((FlowPolicy p) => !p.isSubscriptionSourced),
      isTrue,
    );
    expect(
      saved.pools.every((ExitPool p) => !p.isSubscriptionSourced),
      isTrue,
    );
    expect(_live(engine, 'imported-policy-aaa'), isTrue);
    expect(
      engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'imported-policy-aaa')
          .isSubscriptionSourced,
      isTrue,
    );

    // Copy-current adopts the copy: live markers stripped,
    // stashed subscription assets still subscription.
    engine.selectPreset('preset-minimal',
        subscriptionAssets: SubscriptionAssetChoice.stash);
    final RoutingProfile copied = engine.copyCurrentToUserScene()!;
    expect(
      copied.policies.every(
          (FlowPolicy p) => !p.isTemplateSourced && !p.isSubscriptionSourced),
      isTrue,
    );
    expect(copied.preservedSubscriptionPolicies, hasLength(2));
    expect(
      copied.preservedSubscriptionPolicies
          .every((FlowPolicy p) => p.isSubscriptionSourced),
      isTrue,
    );
    // The built-in template itself is still a template.
    expect(
      stampBuiltinTemplate(
              presetProfiles().firstWhere((p) => p.id == 'preset-daily'))
          .policies
          .every((FlowPolicy p) => p.isTemplateSourced),
      isTrue,
    );
  });

  test('stock backfill only where the source is provable', () async {
    final Directory dir =
        await Directory.systemTemp.createTemp('skylane-sub-backfill-');
    addTearDown(() => dir.deleteTemp());
    FlowPolicy stock(String id) => FlowPolicy(
          id: id,
          name: id,
          flowClass: FlowClass(id: 'class-$id', name: id),
          action: const FlowAction.direct(),
        );
    final RoutingProfile base = RoutingProfile(
      id: 'sub-template-sub1',
      name: '机场',
      policies: <FlowPolicy>[stock('imported-policy-base')],
      pools: <ExitPool>[
        ExitPool(id: 'pool-sub-group', name: '订阅分组', includeAll: true),
      ],
    );
    final StoredState state = StoredState(
      activeProfile: RoutingProfile(
        id: 'sub-template-sub1',
        name: '机场方案',
        policies: <FlowPolicy>[
          stock('imported-policy-aaa'),
          stock('imported-policy-base'),
          stock('pol-mine'),
          stock('policy-unknown'),
        ],
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
          ExitPool(id: 'pool-sub-group', name: '订阅分组', includeAll: true),
          ExitPool(id: 'pool-mine', name: '我的池', includeAll: true),
        ],
        finalPoolId: 'pool-proxy',
      ),
      subscriptionTemplates: <SubscriptionTemplate>[
        SubscriptionTemplate(
          id: 'sub-template-sub1',
          subscriptionId: 'sub1',
          name: '机场',
          profile: RoutingProfile(
            id: 'sub-template-sub1',
            name: '机场',
            policies: <FlowPolicy>[stock('imported-policy-aaa')],
          ),
          baseProfile: base,
        ),
        SubscriptionTemplate(
          id: 'sub-template-sub2',
          subscriptionId: 'sub2',
          name: '另一家',
          profile: RoutingProfile(id: 'sub-template-sub2', name: '另一家'),
          baseProfile: RoutingProfile(
            id: 'sub-template-sub2',
            name: '另一家',
            policies: <FlowPolicy>[stock('imported-policy-ambig')],
          ),
        ),
      ],
      importedProfileBases: <String, RoutingProfile>{
        'sub1': RoutingProfile(
          id: 'sub-template-sub1',
          name: '机场',
          policies: <FlowPolicy>[stock('imported-policy-ambig')],
        ),
      },
      userScenarios: <RoutingProfile>[
        RoutingProfile(
          id: 'user-scene-1',
          name: '我的模板',
          policies: <FlowPolicy>[
            stock('imported-policy-aaa'),
            stock('imported-policy-ambig'),
          ],
        ),
      ],
    );
    await AppStore(directory: dir).save(state);
    final AppController controller =
        AppController(store: AppStore(directory: dir));
    await controller.load();
    final RoutingProfile active = controller.state.activeProfile!;
    String? markerOf(String id) => active.policies
        .firstWhere((FlowPolicy p) => p.id == id)
        .sourceSubscriptionId;
    expect(markerOf('imported-policy-aaa'), 'sub1',
        reason: 'imported-policy-* in the applied subscription scheme');
    expect(markerOf('imported-policy-base'), 'sub1',
        reason: 'id present in the template merge base');
    expect(markerOf('pol-mine'), isNull);
    expect(markerOf('policy-unknown'), isNull,
        reason: 'unprovable stock counts as self-built');
    expect(active.poolById('pool-sub-group')?.sourceSubscriptionId, 'sub1');
    expect(active.poolById('pool-mine')?.sourceSubscriptionId, isNull);
    final RoutingProfile scene = controller.state.userScenarios.single;
    expect(
      scene.policies
          .firstWhere((FlowPolicy p) => p.id == 'imported-policy-aaa')
          .sourceSubscriptionId,
      'sub1',
    );
    expect(
      scene.policies
          .firstWhere((FlowPolicy p) => p.id == 'imported-policy-ambig')
          .sourceSubscriptionId,
      isNull,
      reason: 'two subscriptions claim the id: ambiguous, not guessed',
    );
  });

  testWidgets('notice: remembered preselect, clear needs second confirm',
      (WidgetTester tester) async {
    SubscriptionAssetChoice? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SubscriptionAssetNotice(
            ruleCount: 3,
            poolCount: 2,
            initialChoice: SubscriptionAssetChoice.stash,
            onChoiceChanged: (SubscriptionAssetChoice c) => picked = c,
          ),
        ),
      ),
    );
    expect(find.textContaining('3 条订阅规则'), findsWidgets);
    await tester
        .tap(find.byKey(const ValueKey<String>('subscription-asset-retain')));
    await tester.pump();
    expect(picked, SubscriptionAssetChoice.retain);

    // Clear: cancelling the second confirmation arms nothing.
    await tester
        .tap(find.byKey(const ValueKey<String>('subscription-asset-clear')));
    await tester.pumpAndSettle();
    expect(find.textContaining('3 条订阅规则和 2 个订阅分组'), findsWidgets);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(picked, SubscriptionAssetChoice.retain);

    await tester
        .tap(find.byKey(const ValueKey<String>('subscription-asset-clear')));
    await tester.pumpAndSettle();
    await tester.tap(
        find.byKey(const ValueKey<String>('subscription-clear-confirm-ok')));
    await tester.pumpAndSettle();
    expect(picked, SubscriptionAssetChoice.clear);
    expect(
      find.byKey(const ValueKey<String>('subscription-asset-clear-armed')),
      findsOneWidget,
    );
  });
}
