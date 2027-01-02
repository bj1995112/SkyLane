// Disabled dedicated pools on 代理 → 分组: hidden by default
// behind the 显示已停用 switch, greyed when revealed, and
// deletable with the binding impact stated up front. The
// delete must synchronise rule bindings (unbind / fallback
// follows global / chain hop becomes no-front) and must
// refuse — without mutating anything — when a retained
// final-exit reference still names the pool.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';

ProxyNode _node() => ProxyNode(
      id: 'n1',
      name: 'JP 01',
      protocol: ProxyProtocol.vless,
      server: 'n1.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
      region: 'JP',
    );

FlowPolicy _offRule() => FlowPolicy(
      id: 'pol-off',
      name: '已关规则',
      flowClass: FlowClass(id: 'class-off', name: '已关规则'),
      poolId: 'pool-off',
      enabled: false,
    );

ExitPool _offPool() => ExitPool(
      id: 'pool-off',
      name: '停用专属池',
      includeAll: true,
      originRuleId: 'pol-off',
      generatedByRule: true,
      // User-chosen name: migration otherwise syncs a
      // dedicated pool's name to its rule's name.
      customName: true,
    );

Future<EngineController> _pump(
  WidgetTester tester, {
  required RoutingProfile profile,
  bool withNode = true,
}) async {
  const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(methods, (MethodCall call) async => null);
  const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(events, (MethodCall call) async => null);

  final AppController app = AppController();
  if (withNode) app.state.manualNodes.add(_node());
  app.state.activeProfile = profile;
  final EngineController engine = EngineController(app: app);
  tester.view.physicalSize = const Size(780, 2400);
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
  return engine;
}

/// Opens 分组， turns 显示已停用 on, expands the disabled pool
/// card and taps 删除停用池.
Future<void> _revealAndTapDelete(WidgetTester tester) async {
  await tester.tap(find.textContaining('出口 ·'));
  await tester.pump(const Duration(milliseconds: 300));
  expect(find.text('停用专属池'), findsNothing,
      reason: 'disabled dedicated pool hidden by default');
  expect(find.text('显示已停用'), findsOneWidget);
  await tester.tap(find.byKey(const ValueKey<String>('show-disabled-pools')));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.ensureVisible(find.text('停用专属池'));
  await tester.pump(const Duration(milliseconds: 500));
  // Revealed disabled card is greyed.
  final Iterable<Opacity> opacities = tester.widgetList<Opacity>(
    find.ancestor(
      of: find.text('停用专属池'),
      matching: find.byType(Opacity),
    ),
  );
  expect(opacities.any((Opacity o) => o.opacity < 1), isTrue,
      reason: 'disabled pool card greyed');
  await tester.tap(find.text('停用专属池'));
  await tester.pump(const Duration(milliseconds: 500));
  await tester.ensureVisible(find.text('删除停用池'));
  await tester.pump(const Duration(milliseconds: 500));
  await tester.tap(find.text('删除停用池'));
  await tester.pump(const Duration(milliseconds: 500));
}

RoutingProfile _profile({
  List<FlowPolicy>? policies,
  String? finalPoolId = 'pool-proxy',
  bool finalDirect = false,
}) =>
    RoutingProfile(
      id: 'p1',
      name: '测试场景',
      policies: policies ?? <FlowPolicy>[_offRule()],
      pools: <ExitPool>[
        ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true),
        _offPool(),
      ],
      finalPoolId: finalPoolId,
      finalDirect: finalDirect,
    );

void main() {
  testWidgets('retained final-exit reference blocks delete, nothing mutated',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      profile: _profile(finalPoolId: 'pool-off', finalDirect: true),
    );
    await _revealAndTapDelete(tester);
    expect(find.textContaining('全局兜底保留引用'), findsOneWidget);
    expect(find.textContaining('删除停用池「'), findsNothing,
        reason: 'no confirmation for a blocked delete');
    expect(engine.profile.poolById('pool-off'), isNotNull);
    expect(engine.profile.policies.single.poolId, 'pool-off');
    expect(engine.profile.finalPoolId, 'pool-off');
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelling the impact confirmation changes nothing',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(tester, profile: _profile());
    await _revealAndTapDelete(tester);
    expect(find.textContaining('未绑定出口'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(engine.profile.poolById('pool-off'), isNotNull);
    expect(engine.profile.policies.single.poolId, 'pool-off');
    expect(tester.takeException(), isNull);
  });

  testWidgets('fallback and chain-hop references sync on delete',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      profile: _profile(policies: <FlowPolicy>[
        _offRule(),
        FlowPolicy(
          id: 'pol-other',
          name: '另一条已关规则',
          flowClass: FlowClass(id: 'class-other', name: '另一条已关规则'),
          poolId: 'pool-proxy',
          sharedExit: true,
          enabled: false,
          fallbackPoolId: 'pool-off',
          chainHops: const <ChainHop>[ChainHop.pool('pool-off')],
        ),
      ]),
    );
    await _revealAndTapDelete(tester);
    expect(find.textContaining('兜底出口将改为跟随全局兜底'), findsOneWidget);
    expect(find.textContaining('删除这一跳'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(engine.profile.poolById('pool-off'), isNull);
    final FlowPolicy off =
        engine.profile.policies.firstWhere((FlowPolicy p) => p.id == 'pol-off');
    expect(off.poolId, isNull);
    expect(off.enabled, isFalse);
    final FlowPolicy other = engine.profile.policies
        .firstWhere((FlowPolicy p) => p.id == 'pol-other');
    expect(other.fallbackPoolId, isNull);
    expect(other.chainHops.single.mode, ChainFrontMode.none);
    expect(find.textContaining('已删除，规则绑定已同步解除'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disabled pool manageable with no visible nodes',
      (WidgetTester tester) async {
    final EngineController engine = await _pump(
      tester,
      profile: _profile(),
      withNode: false,
    );
    await _revealAndTapDelete(tester);
    expect(find.textContaining('未绑定出口'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(engine.profile.poolById('pool-off'), isNull);
    expect(engine.profile.policies.single.poolId, isNull);
    expect(tester.takeException(), isNull);
  });
}
