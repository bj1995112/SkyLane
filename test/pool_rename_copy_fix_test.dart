// Rename-copy fix: directly editing a built-in template pool
// and saving under a new name copy-adds a same-name rule and
// its dedicated pool (original template untouched); keeping
// the name edits in place. The pool editor preserves
// customName / showOnHome, and a rename onto a stashed
// （暂存） pool name is refused instead of colliding later.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';
import 'package:skylane/ui/widgets/pool_editor_sheet.dart';

ExitPool _aiTemplate() => ExitPool(
      id: 'pool-ai',
      name: 'AI池',
      includeAll: true,
      sourceTemplateId: 'preset-full',
    );

ExitPool _aiDedicated() => ExitPool(
      id: 'pool-rule-policy-ai',
      name: 'AI服务',
      includeAll: true,
      originRuleId: 'policy-ai',
      originPoolId: 'pool-ai',
      generatedByRule: true,
      sourceTemplateId: 'preset-full',
    );

FlowPolicy _aiPolicy() => FlowPolicy(
      id: 'policy-ai',
      name: 'AI服务',
      flowClass: FlowClass(
        id: 'class-policy-ai',
        name: 'AI服务',
        ruleSetTags: const <String>['ai'],
      ),
      poolId: 'pool-rule-policy-ai',
      sourceTemplateId: 'preset-full',
    );

RoutingProfile _profile({Map<String, ExitPool>? preservedScenePools}) =>
    RoutingProfile(
      id: 'preset-full',
      name: '全功能',
      policies: <FlowPolicy>[_aiPolicy()],
      pools: <ExitPool>[
        ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
        _aiDedicated(),
      ],
      preservedBuiltinPools: <String, ExitPool>{'pool-ai': _aiTemplate()},
      preservedScenePools: preservedScenePools,
      finalPoolId: 'pool-proxy',
    );

void main() {
  group('copyBuiltinTemplatePoolRename', () {
    test(
        'renaming a stashed built-in template adds rule + dedicated pool, '
        'original untouched', () {
      final RoutingProfile profile = _profile();
      final ExitPool edited = _aiTemplate().copyWith(
        name: '我的AI',
        nodeIds: const <String>['jp1'],
        includeAll: false,
        selectorType: SelectorType.smart,
        showOnHome: false,
      );
      expect(isBuiltinTemplatePoolRename(_aiTemplate(), edited), isTrue);

      final copy = copyBuiltinTemplatePoolRename(
        profile: profile,
        original: _aiTemplate(),
        edited: edited,
        newPolicyId: 'pol-1',
      );
      expect(copy, isNotNull);
      final RoutingProfile out = copy!.profile;

      // Original template and its rule are exactly as before.
      expect(out.preservedBuiltinPools['pool-ai']!.name, 'AI池');
      expect(out.preservedBuiltinPools['pool-ai']!.includeAll, isTrue);
      expect(out.policies.first.id, 'policy-ai');
      expect(out.poolById('pool-rule-policy-ai')!.name, 'AI服务');

      // New same-name rule right after the source rule, with
      // its conditions copied, as a user rule.
      expect(out.policies, hasLength(2));
      expect(copy.policy.name, '我的AI');
      expect(out.policies[1].id, 'pol-1');
      expect(copy.policy.flowClass.ruleSetTags, <String>['ai']);
      expect(copy.policy.isTemplateSourced, isFalse);
      expect(copy.policy.sharedExit, isFalse);

      // New dedicated pool appears in the live pool list at
      // the same time, carrying the edited definition.
      expect(out.pools, hasLength(3));
      expect(copy.pool.name, '我的AI');
      expect(copy.pool.isDedicatedPool, isTrue);
      expect(copy.pool.originRuleId, 'pol-1');
      expect(copy.pool.originPoolId, 'pool-ai');
      expect(copy.pool.nodeIds, <String>['jp1']);
      expect(copy.pool.includeAll, isFalse);
      expect(copy.pool.selectorType, SelectorType.smart);
      expect(copy.pool.showOnHome, isFalse);
      expect(copy.pool.customName, isFalse);
      expect(copy.pool.isTemplateSourced, isFalse);
      expect(copy.policy.poolId, copy.pool.id);
    });

    test('renaming a template-sourced dedicated pool copies its rule', () {
      final RoutingProfile profile = _profile();
      final ExitPool edited = _aiDedicated().copyWith(name: '我的AI');
      final copy = copyBuiltinTemplatePoolRename(
        profile: profile,
        original: _aiDedicated(),
        edited: edited,
        newPolicyId: 'pol-2',
      );
      expect(copy, isNotNull);
      expect(copy!.policy.name, '我的AI');
      expect(copy.policy.flowClass.ruleSetTags, <String>['ai']);
      expect(copy.pool.originPoolId, 'pool-rule-policy-ai');
      // Original rule + pool unchanged.
      expect(copy.profile.policies.first.name, 'AI服务');
      expect(copy.profile.poolById('pool-rule-policy-ai')!.name, 'AI服务');
      expect(copy.profile.pools, hasLength(3));
    });

    test('keeping the name is an in-place edit, never a copy', () {
      final ExitPool edited = _aiTemplate().copyWith(
        nodeIds: const <String>['jp1'],
        includeAll: false,
      );
      expect(isBuiltinTemplatePoolRename(_aiTemplate(), edited), isFalse);
      expect(
        copyBuiltinTemplatePoolRename(
          profile: _profile(),
          original: _aiTemplate(),
          edited: edited,
          newPolicyId: 'pol-3',
        ),
        isNull,
      );
    });

    test('user dedicated pool and the catch-all rename in place', () {
      final ExitPool userPool = ExitPool(
        id: 'pool-rule-pol-9',
        name: '我的规则',
        includeAll: true,
        originRuleId: 'pol-9',
        originPoolId: 'pool-ai',
        generatedByRule: true,
      );
      expect(
        isBuiltinTemplatePoolRename(userPool, userPool.copyWith(name: '改名了')),
        isFalse,
      );
      final ExitPool fallback = ExitPool(
        id: 'pool-proxy',
        name: 'Proxy',
        includeAll: true,
        sourceTemplateId: 'preset-full',
      );
      expect(
        isBuiltinTemplatePoolRename(fallback, fallback.copyWith(name: '我的兜底')),
        isFalse,
      );
    });

    test('rename onto a stashed pool name is refused', () {
      final RoutingProfile profile = _profile(
        preservedScenePools: <String, ExitPool>{
          'pool-rule-policy-game': ExitPool(
            id: 'pool-rule-policy-game',
            name: '我的AI',
            includeAll: true,
            originRuleId: 'policy-game',
            generatedByRule: true,
            sourceTemplateId: 'preset-full',
          ),
        },
      );
      final ExitPool edited = _aiTemplate().copyWith(name: '我的AI');
      expect(
        copyBuiltinTemplatePoolRename(
          profile: profile,
          original: _aiTemplate(),
          edited: edited,
          newPolicyId: 'pol-4',
        ),
        isNull,
      );
    });

    test('template with no owning rule starts empty and disabled', () {
      final RoutingProfile profile = RoutingProfile(
        id: 'preset-full',
        name: '全功能',
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
        ],
        preservedBuiltinPools: <String, ExitPool>{'pool-ai': _aiTemplate()},
        finalPoolId: 'pool-proxy',
      );
      final copy = copyBuiltinTemplatePoolRename(
        profile: profile,
        original: _aiTemplate(),
        edited: _aiTemplate().copyWith(name: '我的AI'),
        newPolicyId: 'pol-5',
      );
      expect(copy, isNotNull);
      expect(copy!.policy.enabled, isFalse);
      expect(copy.policy.flowClass.isCatchAll, isTrue);
      expect(copy.pool.isDedicatedPool, isTrue);
      expect(copy.profile.preservedBuiltinPools['pool-ai']!.name, 'AI池');
    });
  });

  group('pool editor preserves customName / showOnHome', () {
    Future<PoolEditorResult? Function()> openEditor(
      WidgetTester tester, {
      required ExitPool existing,
    }) async {
      PoolEditorResult? result;
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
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
                        protocolLabel: 'Shadowsocks',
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
      return () => result;
    }

    testWidgets('no rename: both flags carried over as stored',
        (WidgetTester tester) async {
      final PoolEditorResult? Function() result = await openEditor(
        tester,
        existing: ExitPool(
          id: 'pool-rule-pol-9',
          name: '我的出口',
          includeAll: true,
          originRuleId: 'pol-9',
          generatedByRule: true,
          showOnHome: false,
          customName: true,
        ),
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final ExitPool pool = result()!.pool!;
      expect(pool.name, '我的出口');
      expect(pool.showOnHome, isFalse);
      expect(pool.customName, isTrue);
    });

    testWidgets('rename: customName set, showOnHome still preserved',
        (WidgetTester tester) async {
      final PoolEditorResult? Function() result = await openEditor(
        tester,
        existing: ExitPool(
          id: 'pool-rule-pol-9',
          name: '我的规则',
          includeAll: true,
          originRuleId: 'pol-9',
          generatedByRule: true,
          showOnHome: false,
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('pool-editor-name')),
        '我的出口',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final ExitPool pool = result()!.pool!;
      expect(pool.name, '我的出口');
      expect(pool.showOnHome, isFalse);
      expect(pool.customName, isTrue);
    });
  });

  group('inactiveDedicatedPoolDeletePlan', () {
    RoutingProfile disabledProfile() => RoutingProfile(
          id: 'p1',
          name: '测试',
          policies: <FlowPolicy>[
            FlowPolicy(
              id: 'pol-off',
              name: '已关规则',
              flowClass: FlowClass(id: 'class-off', name: '已关规则'),
              poolId: 'pool-rule-pol-off',
              enabled: false,
            ),
            FlowPolicy(
              id: 'pol-fallback',
              name: '兜底规则',
              flowClass: FlowClass(id: 'class-fb', name: '兜底规则'),
              poolId: 'pool-proxy',
              enabled: false,
              fallbackPoolId: 'pool-rule-pol-off',
              chainHops: const <ChainHop>[ChainHop.pool('pool-rule-pol-off')],
            ),
          ],
          pools: <ExitPool>[
            ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
            ExitPool(
              id: 'pool-rule-pol-off',
              name: '已关规则',
              includeAll: true,
              originRuleId: 'pol-off',
              generatedByRule: true,
            ),
          ],
          finalPoolId: 'pool-proxy',
        );

    test('disabled pool deletes and rule bindings sync with impacts', () {
      final plan = inactiveDedicatedPoolDeletePlan(
        profile: disabledProfile(),
        poolId: 'pool-rule-pol-off',
      );
      expect(plan, isNotNull);
      final RoutingProfile out = plan!.profile;
      expect(out.poolById('pool-rule-pol-off'), isNull);
      final FlowPolicy off =
          out.policies.firstWhere((FlowPolicy p) => p.id == 'pol-off');
      expect(off.poolId, isNull);
      expect(off.enabled, isFalse);
      final FlowPolicy fb =
          out.policies.firstWhere((FlowPolicy p) => p.id == 'pol-fallback');
      expect(fb.fallbackPoolId, isNull);
      expect(fb.chainHops.single.mode, ChainFrontMode.none);
      expect(plan.impacts.join('\n'), contains('未绑定出口'));
      expect(plan.impacts.join('\n'), contains('跟随全局兜底'));
      expect(plan.impacts.join('\n'), contains('删除这一跳'));
    });

    test('active dedicated pool and shared pool are not deletable here', () {
      final RoutingProfile active = disabledProfile().copyWith(
        policies: <FlowPolicy>[
          disabledProfile().policies.first.copyWith(enabled: true),
        ],
      );
      expect(
        inactiveDedicatedPoolDeletePlan(
            profile: active, poolId: 'pool-rule-pol-off'),
        isNull,
      );
      expect(
        inactiveDedicatedPoolDeletePlan(
            profile: disabledProfile(), poolId: 'pool-proxy'),
        isNull,
      );
    });

    test('direct pin survives, only its retained pool goes', () {
      final RoutingProfile profile = RoutingProfile(
        id: 'p1',
        name: '测试',
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'pol-pin',
            name: '指定规则',
            flowClass: FlowClass(id: 'class-pin', name: '指定规则'),
            poolId: 'pool-rule-pol-pin',
            selectorType: SelectorType.manual,
            selectedNodeId: 'n1',
          ),
        ],
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
          ExitPool(
            id: 'pool-rule-pol-pin',
            name: '指定规则',
            includeAll: true,
            originRuleId: 'pol-pin',
            generatedByRule: true,
          ),
        ],
        finalPoolId: 'pool-proxy',
      );
      final plan = inactiveDedicatedPoolDeletePlan(
        profile: profile,
        poolId: 'pool-rule-pol-pin',
      );
      expect(plan, isNotNull);
      final FlowPolicy pin = plan!.profile.policies.single;
      expect(pin.poolId, isNull);
      expect(pin.directNodeId, 'n1');
      expect(plan.impacts.join('\n'), contains('单节点指定保留'));
    });
  });

  testWidgets('代理分组默认隐藏停用专属池，开关显示后可删除并同步解绑', (WidgetTester tester) async {
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);

    final AppController app = AppController();
    app.state.subscriptions.add(Subscription(
      id: 'sub1',
      name: '订阅A',
      url: 'https://example.com/sub',
      nodes: <ProxyNode>[
        ProxyNode(
          id: 'n1',
          name: 'JP 01',
          protocol: ProxyProtocol.vless,
          server: 'n1.example.com',
          port: 443,
          uuid: '00000000-0000-4000-8000-000000000001',
          region: 'JP',
          subscriptionId: 'sub1',
        ),
      ],
      lastUpdatedAt: DateTime(2026, 12, 1),
    ));
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试场景',
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol-off',
          name: '已关规则',
          flowClass: FlowClass(id: 'class-off', name: '已关规则'),
          poolId: 'pool-rule-pol-off',
          enabled: false,
        ),
      ],
      pools: <ExitPool>[
        ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
        ExitPool(
          id: 'pool-rule-pol-off',
          name: '停用专属池',
          includeAll: true,
          originRuleId: 'pol-off',
          generatedByRule: true,
          customName: true,
        ),
      ],
      finalPoolId: 'pool-proxy',
    );
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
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
    await tester.pump(const Duration(milliseconds: 300));
    // Segment count excludes the hidden disabled pool.
    await tester.tap(find.text('出口 · 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('兜底池'), findsWidgets);
    expect(find.text('停用专属池'), findsNothing);
    expect(find.text('显示已停用'), findsOneWidget);
    expect(find.textContaining('已停用专属池 1 个'), findsOneWidget);
    expect(find.textContaining('规则已关闭或已不使用该池'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('show-disabled-pools')));
    await tester.pump(const Duration(milliseconds: 300));
    // The revealed card sits below the fold; scroll it in.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('停用专属池'), findsOneWidget);

    // Expand the disabled pool card and delete it; the
    // confirmation states the binding impact first.
    // ensureVisible jumps the scroll position immediately,
    // but the target's rect only updates on the next frame:
    // pump before tapping, or the tap uses the stale
    // off-screen center and misses the real button.
    await tester.ensureVisible(find.text('停用专属池'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('停用专属池'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('删除停用池'));
    await tester.pump(const Duration(milliseconds: 300));
    // The delete action is now genuinely on screen.
    final Rect deleteRect = tester.getRect(find.text('删除停用池'));
    expect(deleteRect.top, greaterThanOrEqualTo(0));
    expect(deleteRect.bottom, lessThanOrEqualTo(844));
    await tester.tap(find.text('删除停用池'));
    await tester.pumpAndSettle();
    expect(find.textContaining('未绑定出口'), findsOneWidget);
    expect(find.textContaining('规则本身不删除'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(engine.profile.poolById('pool-rule-pol-off'), isNull);
    expect(engine.profile.policies.single.poolId, isNull);
    expect(engine.profile.policies.single.enabled, isFalse);
    expect(tester.takeException(), isNull);
  });
}
