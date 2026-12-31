// Lane C 池收敛与多池展示：
// - 预置模板池退出活列表，只作克隆来源（preservedBuiltinPools
//   暂存）；存量无引用模板移暂存，有引用（绑定/兜底/链跳/默认
//   出口）保留活列表并标注。
// - showOnHome 池属性：预置/手动/专属默认全开，用户可关，
//   旧 JSON 默认开；homePools 是首页多池的唯一口径（只含活池，
//   暂存模板不进首页，与 dashboard 活池口径一致）。
// - 代理页：兜底/手动主列表 + 规则专属池折叠 + 预置模板池
//   单独折叠标注克隆；池卡提供显示在首页开关；懒构建 +
//   签名短路（流量通知不整页重建）。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';

ExitPool _fallback({bool showOnHome = true}) => ExitPool(
      id: kFallbackPoolId,
      name: 'Proxy',
      includeAll: true,
      showOnHome: showOnHome,
    );

ExitPool _ai({bool showOnHome = true, SelectorType? mode}) => ExitPool(
      id: kAiPoolId,
      name: 'AI池',
      includeAll: true,
      showOnHome: showOnHome,
      selectorType: mode ?? SelectorType.auto,
    );

FlowPolicy _policy(
  String id, {
  String? poolId,
  String? fallbackPoolId,
  List<ChainHop> chainHops = const <ChainHop>[],
  bool directPin = false,
}) =>
    FlowPolicy(
      id: id,
      name: id,
      flowClass: FlowClass(id: 'cls-$id', name: id),
      poolId: poolId,
      fallbackPoolId: fallbackPoolId,
      chainHops: chainHops,
      selectorType: directPin ? SelectorType.manual : SelectorType.auto,
      selectedNodeId: directPin ? 'n1' : null,
    );

RoutingProfile _profile({
  List<ExitPool>? pools,
  List<FlowPolicy> policies = const <FlowPolicy>[],
  String? finalPoolId = kFallbackPoolId,
  Map<String, ExitPool> preserved = const <String, ExitPool>{},
}) =>
    RoutingProfile(
      id: 'p1',
      name: '测试',
      pools: pools ?? <ExitPool>[_fallback(), _ai()],
      policies: policies,
      finalPoolId: finalPoolId,
      preservedBuiltinPools: preserved,
    );

void main() {
  group('showOnHome model', () {
    test('defaults on for preset/manual/dedicated, old JSON defaults on', () {
      expect(_ai().showOnHome, isTrue);
      expect(ExitPool(id: 'pool-x', name: '手动池').showOnHome, isTrue);
      final ExitPool old = ExitPool.fromJson(<String, dynamic>{
        'id': 'pool-x',
        'name': '旧池',
      });
      expect(old.showOnHome, isTrue);
      // Shown pools keep the pre-showOnHome JSON shape.
      expect(old.toJson().containsKey('showOnHome'), isFalse);
    });

    test('explicit off round-trips and copyWith toggles', () {
      final ExitPool hidden = _ai(showOnHome: false);
      expect(hidden.toJson()['showOnHome'], isFalse);
      expect(ExitPool.fromJson(hidden.toJson()).showOnHome, isFalse);
      expect(hidden.copyWith(showOnHome: true).showOnHome, isTrue);
      expect(hidden.copyWithIdentity(name: 'AI池2').showOnHome, isFalse);
    });

    test('dedicated clone defaults on even from a hidden template', () {
      final ExitPool clone = clonePoolForRule(
        template: _ai(showOnHome: false),
        ruleId: 'pol-1',
        ruleName: 'AI规则',
        existingPools: <ExitPool>[_fallback(), _ai(showOnHome: false)],
      );
      expect(clone.showOnHome, isTrue);
      expect(clone.isDedicatedPool, isTrue);
      expect(clone.originPoolId, kAiPoolId);
    });
  });

  group('template pool convergence', () {
    test('unreferenced template stashes, fallback/manual/dedicated stay', () {
      final ExitPool manual = ExitPool(id: 'pool-mine', name: '我的池');
      final ExitPool dedicated = ExitPool(
        id: 'pool-rule-1',
        name: '规则一',
        originRuleId: 'pol-1',
        generatedByRule: true,
      );
      final RoutingProfile out = stashUnreferencedTemplatePools(_profile(
        pools: <ExitPool>[_fallback(), _ai(), manual, dedicated],
      ));
      expect(out.pools.map((ExitPool p) => p.id),
          <String>[kFallbackPoolId, 'pool-mine', 'pool-rule-1']);
      expect(out.preservedBuiltinPools[kAiPoolId]?.name, 'AI池');
      expect(out.isPreservedTemplatePool(kAiPoolId), isTrue);
      // Idempotent: second pass is identity.
      expect(identical(stashUnreferencedTemplatePools(out), out), isTrue);
    });

    test('customized template definition is kept exactly in the stash', () {
      final ExitPool custom = _ai(showOnHome: false, mode: SelectorType.smart)
          .copyWith(nodeIds: <String>['n1'], includeAll: false);
      final RoutingProfile out =
          stashUnreferencedTemplatePools(_profile(pools: <ExitPool>[
        _fallback(),
        custom,
      ]));
      final ExitPool stashed = out.preservedBuiltinPools[kAiPoolId]!;
      expect(stashed.nodeIds, <String>['n1']);
      expect(stashed.selectorType, SelectorType.smart);
      expect(stashed.showOnHome, isFalse);
    });

    test('referenced template stays live: binding/fallback/hop/final', () {
      for (final RoutingProfile profile in <RoutingProfile>[
        _profile(policies: <FlowPolicy>[_policy('pol-1', poolId: kAiPoolId)]),
        _profile(policies: <FlowPolicy>[
          _policy('pol-1', poolId: kFallbackPoolId, fallbackPoolId: kAiPoolId)
        ]),
        _profile(policies: <FlowPolicy>[
          _policy('pol-1',
              poolId: kFallbackPoolId,
              chainHops: const <ChainHop>[ChainHop.pool(kAiPoolId)])
        ]),
        _profile(finalPoolId: kAiPoolId),
      ]) {
        final RoutingProfile out = stashUnreferencedTemplatePools(profile);
        expect(out.poolById(kAiPoolId), isNotNull);
        expect(out.preservedBuiltinPools.containsKey(kAiPoolId), isFalse);
        expect(out.isPoolReferenced(kAiPoolId), isTrue);
      }
    });

    test('stale stash copy of a live pool is dropped', () {
      final RoutingProfile out = stashUnreferencedTemplatePools(_profile(
        policies: <FlowPolicy>[_policy('pol-1', poolId: kAiPoolId)],
        preserved: <String, ExitPool>{kAiPoolId: _ai(mode: SelectorType.smart)},
      ));
      expect(out.preservedBuiltinPools, isEmpty);
      expect(out.poolById(kAiPoolId)!.selectorType, SelectorType.auto);
    });

    test('migration clones template-bound rule, then template stashes', () {
      final RoutingProfile out = migrateProfileSimpleGroups(_profile(
        policies: <FlowPolicy>[_policy('pol-1', poolId: kAiPoolId)],
      ));
      final String bound = out.policies.single.poolId!;
      expect(bound, isNot(kAiPoolId));
      expect(out.poolById(bound)!.isDedicatedPool, isTrue);
      expect(out.poolById(kAiPoolId), isNull);
      expect(out.preservedBuiltinPools[kAiPoolId], isNotNull);
    });

    test('direct pin retaining template keeps it live (referenced)', () {
      final RoutingProfile out = migrateProfileSimpleGroups(_profile(
        policies: <FlowPolicy>[
          _policy('pol-1', poolId: kAiPoolId, directPin: true)
        ],
      ));
      expect(out.policies.single.poolId, kAiPoolId);
      expect(out.poolById(kAiPoolId), isNotNull);
    });

    test('stock JSON load converges unreferenced templates', () {
      final RoutingProfile stock = _profile(
        policies: <FlowPolicy>[_policy('pol-1', poolId: kFallbackPoolId)],
      );
      final RoutingProfile loaded = RoutingProfile.fromJson(stock.toJson());
      expect(loaded.poolById(kAiPoolId), isNull);
      expect(loaded.preservedBuiltinPools[kAiPoolId]?.name, 'AI池');
      // Round-trip keeps the stash.
      final RoutingProfile again = RoutingProfile.fromJson(loaded.toJson());
      expect(again.preservedBuiltinPools[kAiPoolId]?.name, 'AI池');
    });

    test('clone sources include stashed templates, never dedicated', () {
      final RoutingProfile out = stashUnreferencedTemplatePools(_profile(
        pools: <ExitPool>[
          _fallback(),
          _ai(),
          ExitPool(id: 'pool-mine', name: '我的池'),
          ExitPool(
              id: 'pool-rule-1',
              name: '规则一',
              originRuleId: 'pol-1',
              generatedByRule: true),
        ],
      ));
      expect(out.cloneSourcePools.map((ExitPool p) => p.id),
          <String>[kFallbackPoolId, 'pool-mine', kAiPoolId]);
      expect(out.poolOrPreservedById(kAiPoolId)?.name, 'AI池');
    });
  });

  group('homePools', () {
    test('order: fallback, live templates, manual, dedicated; hidden excluded',
        () {
      // AI池 is referenced as a fallback, so it stays live and
      // keeps its reserved-order slot; an unreferenced template
      // would be stashed and leave homePools entirely.
      final RoutingProfile profile = stashUnreferencedTemplatePools(_profile(
        policies: <FlowPolicy>[
          _policy('pol-x', poolId: 'pool-mine', fallbackPoolId: kAiPoolId),
        ],
        pools: <ExitPool>[
          ExitPool(
              id: 'pool-rule-1',
              name: '规则一',
              originRuleId: 'pol-1',
              generatedByRule: true),
          ExitPool(id: 'pool-mine', name: '我的池'),
          _ai(),
          _fallback(),
          ExitPool(id: 'pool-hidden', name: '隐藏池', showOnHome: false),
        ],
      ));
      expect(profile.homePools.map((ExitPool p) => p.id),
          <String>[kFallbackPoolId, kAiPoolId, 'pool-mine', 'pool-rule-1']);
    });

    test('stashed template never shows on home; live shown one does', () {
      // Clone-source-only templates stay off home even with
      // showOnHome on (dashboard live-pool口径); the flag only
      // takes effect once the template is live again.
      for (final bool shown in <bool>[false, true]) {
        final RoutingProfile stashed = _profile(
          pools: <ExitPool>[_fallback()],
          preserved: <String, ExitPool>{kAiPoolId: _ai(showOnHome: shown)},
        );
        expect(stashed.homePools.map((ExitPool p) => p.id),
            <String>[kFallbackPoolId],
            reason: 'stashed template showOnHome=$shown');
      }
      final RoutingProfile live = _profile(
        pools: <ExitPool>[_fallback(), _ai()],
      );
      expect(live.homePools.map((ExitPool p) => p.id),
          <String>[kFallbackPoolId, kAiPoolId]);
      final RoutingProfile liveHidden = _profile(
        pools: <ExitPool>[_fallback(), _ai(showOnHome: false)],
      );
      expect(liveHidden.homePools.map((ExitPool p) => p.id),
          <String>[kFallbackPoolId]);
    });
  });

  group('proxy page signature', () {
    int sig({
      int state = 1,
      int latency = 1,
      int profile = 7,
      bool connected = true,
      Object? current = 'n1',
      int minute = 100,
    }) =>
        proxyPageSyncSignature(
          stateRevision: state,
          latencyRevision: latency,
          profileIdentity: profile,
          connected: connected,
          primaryPoolId: kFallbackPoolId,
          poolCurrents: <Object?>[current],
          poolTimings: const <Object?>[42],
          minuteBucket: minute,
        );

    test('traffic-like notify (nothing rendered changed) is equal', () {
      expect(sig(), sig());
    });

    test('rendered changes move the signature', () {
      expect(sig(state: 2), isNot(sig()));
      expect(sig(latency: 2), isNot(sig()));
      expect(sig(profile: 8), isNot(sig()));
      expect(sig(connected: false), isNot(sig()));
      expect(sig(current: 'n2'), isNot(sig()));
      expect(sig(minute: 101), isNot(sig()));
    });
  });

  group('stashed template engine writes', () {
    EngineController engineWithStashedAi() {
      final AppController app = AppController();
      final EngineController engine = EngineController(app: app);
      addTearDown(engine.dispose);
      engine.setProfile(RoutingProfile(
        id: 'p1',
        name: '测试',
        pools: <ExitPool>[_fallback()],
        policies: <FlowPolicy>[_policy('pol-1', poolId: kFallbackPoolId)],
        finalPoolId: kFallbackPoolId,
        preservedBuiltinPools: <String, ExitPool>{kAiPoolId: _ai()},
      ));
      return engine;
    }

    test('updatePolicy picking a stashed template clones dedicated', () {
      final EngineController engine = engineWithStashedAi();
      engine.updatePolicy('pol-1', poolId: kAiPoolId);
      final FlowPolicy policy = engine.profile.policies.single;
      expect(policy.poolId, isNot(kAiPoolId),
          reason: 'rule must not bind the stashed template id');
      final ExitPool dedicated = engine.profile.poolById(policy.poolId)!;
      expect(dedicated.isDedicatedPool, isTrue);
      expect(dedicated.originPoolId, kAiPoolId);
      // Template itself stays stashed, untouched.
      expect(engine.profile.poolById(kAiPoolId), isNull);
      expect(engine.profile.isPreservedTemplatePool(kAiPoolId), isTrue);
    });

    test('setPoolSelector / setPoolNodeExcluded write the stash', () {
      final EngineController engine = engineWithStashedAi();
      engine.setPoolSelector(kAiPoolId,
          selectorType: SelectorType.manual, selectedNodeId: 'n1');
      ExitPool stashed = engine.profile.preservedBuiltinPools[kAiPoolId]!;
      expect(stashed.selectorType, SelectorType.manual);
      expect(stashed.selectedNodeId, 'n1');
      expect(engine.profile.poolById(kAiPoolId), isNull,
          reason: 'selector edit must not resurrect the template');

      engine.setPoolNodeExcluded(kAiPoolId, 'n1', true);
      stashed = engine.profile.preservedBuiltinPools[kAiPoolId]!;
      expect(stashed.excludedNodeIds, contains('n1'));
      expect(stashed.selectedNodeId, isNull,
          reason: 'excluding the pinned node clears the stash pin');
      expect(engine.profile.poolById(kAiPoolId), isNull);

      engine.setPoolNodeExcluded(kAiPoolId, 'n1', false);
      expect(engine.profile.preservedBuiltinPools[kAiPoolId]!.excludedNodeIds,
          isNot(contains('n1')));
    });

    test('upsertPool edits stash in place; default-exit reference heals live',
        () {
      final EngineController engine = engineWithStashedAi();
      engine.upsertPool(_ai(mode: SelectorType.smart)
          .copyWith(nodeIds: const <String>['n1'], includeAll: false));
      expect(engine.profile.poolById(kAiPoolId), isNull,
          reason: 'editing a stashed template must not resurrect it');
      final ExitPool stashed = engine.profile.preservedBuiltinPools[kAiPoolId]!;
      expect(stashed.selectorType, SelectorType.smart);
      expect(stashed.nodeIds, <String>['n1']);

      // Once it is the default exit, the definition is live
      // wiring: an upsert materialises it and clears the stash.
      engine.setProfile(engine.profile.copyWith(finalPoolId: kAiPoolId));
      engine.upsertPool(stashed);
      expect(engine.profile.poolById(kAiPoolId), isNotNull);
      expect(
          engine.profile.preservedBuiltinPools.containsKey(kAiPoolId), isFalse);
    });
  });

  group('proxy page folds + showOnHome switch', () {
    setUpAll(() {
      const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methods, (MethodCall call) async => null);
      const MethodChannel events =
          MethodChannel('com.skylane.app/kernel_events');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(events, (MethodCall call) async => null);
    });

    ProxyNode node(String id) => ProxyNode(
          id: id,
          name: id,
          protocol: ProxyProtocol.vless,
          server: '$id.example.com',
          port: 443,
          uuid: '00000000-0000-4000-8000-000000000001',
          region: 'HK',
        );

    testWidgets('three sections, template fold, home switch writes stash',
        (WidgetTester tester) async {
      final AppController app = AppController();
      app.state.manualNodes.addAll(<ProxyNode>[node('n1'), node('n2')]);
      app.state.activeProfile = RoutingProfile(
        id: 'p1',
        name: '测试',
        pools: <ExitPool>[
          _fallback(),
          ExitPool(id: 'pool-mine', name: '我的池', includeAll: true),
          ExitPool(
            id: 'pool-rule-1',
            name: 'AI规则',
            includeAll: true,
            originRuleId: 'pol-1',
            originPoolId: kAiPoolId,
            generatedByRule: true,
          ),
        ],
        policies: <FlowPolicy>[_policy('pol-1', poolId: 'pool-rule-1')],
        finalPoolId: kFallbackPoolId,
        preservedBuiltinPools: <String, ExitPool>{kAiPoolId: _ai()},
      );
      final EngineController engine = EngineController(app: app);
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SubscriptionsPage(
            controller: app,
            engine: engine,
            askImportScope: true,
            onAskImportScopeChanged: (_) {},
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('分组 · 4'));
      await tester.pump(const Duration(milliseconds: 300));
      // Main list: fallback + manual. Folds renamed/separate.
      expect(find.text('Proxy'), findsOneWidget);
      expect(find.text('我的池'), findsOneWidget);
      expect(find.text('规则专属池 · 1'), findsOneWidget);
      expect(find.text('预置模板池 · 1'), findsOneWidget);
      expect(find.textContaining('只作克隆来源'), findsOneWidget);
      expect(find.text('AI池'), findsNothing);
      expect(find.text('AI规则'), findsNothing);

      // Template fold expands to the stashed template card.
      await tester.ensureVisible(find.text('预置模板池 · 1'));
      await tester.tap(find.text('预置模板池 · 1'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('AI池'), findsOneWidget);
      expect(find.textContaining('克隆来源 · 新建规则时克隆'), findsOneWidget);

      // Expand template: mode chips + 显示在首页 switch write stash.
      await tester.ensureVisible(find.text('AI池'));
      await tester.tap(find.text('AI池'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('显示在首页'), findsOneWidget);
      final Finder homeSwitch =
          find.byKey(const ValueKey<String>('show-on-home-pool-ai'));
      await tester.ensureVisible(homeSwitch);
      await tester.tap(homeSwitch);
      await tester.pump(const Duration(milliseconds: 300));
      expect(engine.profile.poolById(kAiPoolId), isNull,
          reason: 'toggling home visibility must not resurrect the template');
      expect(
          engine.profile.preservedBuiltinPools[kAiPoolId]!.showOnHome, isFalse);
      expect(engine.profile.homePools.map((ExitPool p) => p.id),
          isNot(contains(kAiPoolId)));
      expect(tester.takeException(), isNull);
    });

    testWidgets('group cards build lazily (off-screen cards absent)',
        (WidgetTester tester) async {
      final AppController app = AppController();
      app.state.manualNodes.add(node('n1'));
      app.state.activeProfile = RoutingProfile(
        id: 'p1',
        name: '测试',
        pools: <ExitPool>[
          _fallback(),
          for (int i = 0; i < 30; i++)
            ExitPool(id: 'pool-m$i', name: '手动池$i', includeAll: true),
        ],
        finalPoolId: kFallbackPoolId,
      );
      final EngineController engine = EngineController(app: app);
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SubscriptionsPage(
            controller: app,
            engine: engine,
            askImportScope: true,
            onAskImportScopeChanged: (_) {},
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('分组 · 31'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('手动池0'), findsOneWidget);
      expect(find.text('手动池29'), findsNothing,
          reason: 'lazy sliver must not build far off-screen cards');
      expect(tester.takeException(), isNull);
    });
  });
}
