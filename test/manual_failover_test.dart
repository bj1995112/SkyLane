/// Manual fault switching （手动故障切换）: one global switch
/// (default on) for pool group pins and direct single-node
/// rule pins alike;
/// manual pins are never probed on a timer and never move for
/// latency — only a confirmed fault (evidence + directed retest,
/// or two directed probes after a health failure) moves the pin
/// to the fastest available member of the same pool, staying
/// manual, with a persisted explanation the exit card shows.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/widgets/manual_failover_switch.dart';

import 'temp_dir_cleanup.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true},
    );

RoutingProfile _profile({
  SelectorType poolSelector = SelectorType.manual,
  String? poolSelected = 'hk1',
  List<FlowPolicy>? policies,
}) =>
    RoutingProfile(
      id: 'p1',
      name: '测试场景',
      finalPoolId: 'pool-main',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-main',
          name: 'Proxy',
          nodeIds: const <String>['hk1', 'jp1', 'us1'],
          selectorType: poolSelector,
          selectedNodeId: poolSelected,
          includeDirect: true,
        ),
      ],
      policies: policies ??
          <FlowPolicy>[
            FlowPolicy(
              id: 'pol-mirror',
              name: '兜底代理',
              flowClass: FlowClass(id: 'cls-1', name: '全部'),
              poolId: 'pool-main',
              selectorType: SelectorType.manual,
              selectedNodeId: 'hk1',
            ),
            FlowPolicy(
              id: 'pol-rule',
              name: 'AI 服务',
              flowClass: FlowClass(id: 'cls-2', name: 'AI'),
              poolId: 'pool-main',
              selectorType: SelectorType.manual,
              selectedNodeId: 'us1',
            ),
          ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = MethodChannel('com.skylane.app/kernel');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.skylane.app/kernel_events'),
      (MethodCall call) async => null,
    );
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      return switch (call.method) {
        'prepareVpn' => true,
        'start' => true,
        'stop' => true,
        'urlTestGroup' => true,
        'selectOutbound' => true,
        'getStatus' => <String, Object?>{
            'state': 'starting',
            'sinceEpochMs': 0,
            'coreVersion': '1.14.11',
          },
        _ => null,
      };
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<({AppController app, EngineController engine, Directory dir})> setup({
    required Map<String, ProbeResult> probeResults,
    RoutingProfile? profile,
    DateTime Function()? clock,
    List<int>? probeCalls,
  }) async {
    final Directory dir =
        await Directory.systemTemp.createTemp('skylane-manual-failover-');
    addTearDown(() => dir.deleteTemp());
    final AppController app = AppController(store: AppStore(directory: dir));
    addTearDown(app.dispose);
    app.state.manualNodes.addAll(<ProxyNode>[
      _node('hk1', '香港 01'),
      _node('jp1', '日本 01'),
      _node('us1', '美国 01')
    ]);
    app.state.activeProfile = profile ?? _profile();
    final EngineController engine = EngineController(
      app: app,
      clock: clock,
      manualFailoverProbe: (
        ProxyNode node,
        ExitPool pool,
        FlowPolicy? policy, {
        required bool candidate,
      }) async {
        probeCalls?.add(1);
        return probeResults[node.id] ?? const ProbeResult(error: '连接超时');
      },
    );
    addTearDown(engine.dispose);
    expect(await engine.connect(), isTrue);
    engine.debugIngestKernelEvent(
        const KernelStateEvent(KernelState.running, null));
    expect(engine.connected, isTrue);
    return (app: app, engine: engine, dir: dir);
  }

  group('global switch: default / persistence / backup validation', () {
    test('defaults on, old data defaults on, round-trips', () {
      expect(AppSettings().manualFailoverEnabled, isTrue);
      expect(AppSettings.fromJson(<String, dynamic>{}).manualFailoverEnabled,
          isTrue);
      final AppSettings off = AppSettings(manualFailoverEnabled: false);
      expect(AppSettings.fromJson(off.toJson()).manualFailoverEnabled, isFalse);
    });

    test('event round-trips and backup shape validation covers both', () {
      final AppSettings settings = AppSettings(
        manualFailoverEnabled: false,
        manualFailoverEvents: <ManualFailoverEvent>[
          ManualFailoverEvent(
            at: DateTime(2026, 12, 30, 23, 52),
            scope: 'pool',
            poolId: 'pool-main',
            fromNodeId: 'hk1',
            fromNodeName: '香港 01',
            toNodeId: 'jp1',
            toNodeName: '日本 01',
            reason: '超时',
          ),
        ],
      );
      final AppSettings restored = AppSettings.fromJson(settings.toJson());
      expect(restored.manualFailoverEvents.single.toNodeId, 'jp1');
      expect(
        restored.manualFailoverEvents.single
            .describe(now: DateTime(2026, 12, 30, 23, 55)),
        '23:52 因故障已切换：原香港 01超时→现日本 01，仍为手动',
      );

      final Map<String, dynamic> good = <String, dynamic>{
        'settings': settings.toJson(),
      };
      expect(damagedStoredStateSections(good), isNot(contains('settings')));
      final Map<String, dynamic> badSwitch = <String, dynamic>{
        'settings': <String, dynamic>{'manualFailoverEnabled': 'yes'},
      };
      expect(damagedStoredStateSections(badSwitch), contains('settings'));
      final Map<String, dynamic> badEvent = <String, dynamic>{
        'settings': <String, dynamic>{
          'manualFailoverEvents': <Map<String, dynamic>>[
            <String, dynamic>{'at': 123, 'scope': 'pool'},
          ],
        },
      };
      expect(damagedStoredStateSections(badEvent), contains('settings'));
    });
  });

  group('confirmed fault switching', () {
    test(
        'pool pin + same-node rule pin: evidence + retest failure '
        'switches both own pins, stays manual, distinct rule '
        'untouched', () async {
      final setupResult = await setup(probeResults: <String, ProbeResult>{
        'hk1': const ProbeResult(error: '连接超时'),
        'jp1': const ProbeResult(latencyMs: 60),
        'us1': const ProbeResult(latencyMs: 180),
      });
      final EngineController engine = setupResult.engine;
      final List<ManualFailoverEvent> switched =
          await engine.checkManualFailover(
        trigger: 'test',
        evidenceNodeIds: <String>{'hk1'},
      );
      // v2: the mirror rule (same pin) migrated onto its own
      // dedicated clone of the pool; template pool and
      // dedicated pool are two manual pins and fault-switch
      // independently — both move off the dead node.
      expect(switched, hasLength(2));
      final ExitPool pool = engine.profile.poolById('pool-main')!;
      expect(pool.selectorType, SelectorType.manual);
      expect(pool.selectedNodeId, 'jp1', reason: 'fastest available member');
      final FlowPolicy mirror =
          engine.profile.policies.firstWhere((p) => p.id == 'pol-mirror');
      expect(mirror.hasDirectPin, isFalse);
      expect(mirror.selectedNodeId, isNull);
      expect(engine.profile.poolById(mirror.poolId)!.selectedNodeId, 'jp1',
          reason: 'mirror 专属池 pin 独立故障切换');
      final FlowPolicy rule =
          engine.profile.policies.firstWhere((p) => p.id == 'pol-rule');
      expect(rule.selectedNodeId, 'us1',
          reason: 'a rule pinning its own node is not overwritten');
      // Persisted explanations, visible after a restart (settings).
      expect(setupResult.app.settings.manualFailoverEvents, hasLength(2));
      expect(
          engine.latestManualFailoverForPool('pool-main')?.fromNodeId, 'hk1');
      expect(
          engine.latestManualFailoverForPolicy('pol-mirror')?.toNodeId, 'jp1');

      // User moves the template pool pin by hand: its
      // explanation clears; the mirror rule's dedicated-pool
      // explanation is a different pin and stays.
      engine.setPoolSelector('pool-main',
          selectorType: SelectorType.manual, selectedNodeId: 'us1');
      expect(engine.latestManualFailoverForPool('pool-main'), isNull);
      expect(setupResult.app.settings.manualFailoverEvents, hasLength(1));
      expect(
          engine.latestManualFailoverForPolicy('pol-mirror')?.toNodeId, 'jp1');
    });

    test('direct-pin node switches only that rule', () async {
      final setupResult = await setup(
        profile: _profile(
          poolSelector: SelectorType.auto,
          poolSelected: null,
          policies: <FlowPolicy>[
            FlowPolicy(
              id: 'pol-rule',
              name: 'AI 服务',
              flowClass: FlowClass(id: 'cls-2', name: 'AI'),
              poolId: 'pool-main',
              selectorType: SelectorType.manual,
              selectedNodeId: 'us1',
            ),
          ],
        ),
        probeResults: <String, ProbeResult>{
          'hk1': const ProbeResult(latencyMs: 90),
          'jp1': const ProbeResult(latencyMs: 60),
          'us1': const ProbeResult(error: '未连通'),
        },
      );
      final EngineController engine = setupResult.engine;
      final List<ManualFailoverEvent> switched =
          await engine.checkManualFailover(
        trigger: 'test',
        evidenceNodeIds: <String>{'us1'},
      );
      expect(switched.single.scope, 'policy');
      final FlowPolicy rule =
          engine.profile.policies.firstWhere((p) => p.id == 'pol-rule');
      expect(rule.selectorType, SelectorType.manual);
      expect(rule.selectedNodeId, 'jp1');
      final ExitPool pool = engine.profile.poolById('pool-main')!;
      expect(pool.selectorType, SelectorType.auto,
          reason: 'the shared pool mode is untouched');
      expect(
          engine.latestManualFailoverForPolicy('pol-rule')?.fromNodeId, 'us1');
    });

    test('retest success (even slow) never switches for latency', () async {
      final setupResult = await setup(probeResults: <String, ProbeResult>{
        'hk1': const ProbeResult(latencyMs: 3000),
        'jp1': const ProbeResult(latencyMs: 60),
        'us1': const ProbeResult(latencyMs: 180),
      });
      final List<ManualFailoverEvent> switched =
          await setupResult.engine.checkManualFailover(
        trigger: 'test',
        evidenceNodeIds: <String>{'hk1'},
      );
      expect(switched, isEmpty);
      expect(setupResult.engine.profile.poolById('pool-main')!.selectedNodeId,
          'hk1');
    });

    test('no available member: no switch, no event, no fake success', () async {
      final setupResult = await setup(probeResults: <String, ProbeResult>{
        'hk1': const ProbeResult(error: '连接超时'),
        'jp1': const ProbeResult(error: '连接超时'),
        'us1': const ProbeResult(error: '未连通'),
      });
      final List<ManualFailoverEvent> switched =
          await setupResult.engine.checkManualFailover(
        trigger: 'test',
        evidenceNodeIds: <String>{'hk1'},
      );
      expect(switched, isEmpty);
      expect(setupResult.engine.profile.poolById('pool-main')!.selectedNodeId,
          'hk1');
      expect(setupResult.app.settings.manualFailoverEvents, isEmpty);
    });

    test('global switch off: confirmed fault does not switch', () async {
      final setupResult = await setup(probeResults: <String, ProbeResult>{
        'hk1': const ProbeResult(error: '连接超时'),
        'jp1': const ProbeResult(latencyMs: 60),
        'us1': const ProbeResult(latencyMs: 180),
      });
      setupResult.engine.setManualFailoverEnabled(false);
      expect(setupResult.app.settings.manualFailoverEnabled, isFalse);
      final List<ManualFailoverEvent> switched =
          await setupResult.engine.checkManualFailover(
        trigger: 'test',
        evidenceNodeIds: <String>{'hk1'},
      );
      expect(switched, isEmpty);
      expect(setupResult.engine.profile.poolById('pool-main')!.selectedNodeId,
          'hk1');
    });

    test('directed trigger needs two failures; debounce + cooldown hold',
        () async {
      DateTime now = DateTime(2026, 12, 30, 23, 52);
      final List<int> calls = <int>[];
      final Map<String, ProbeResult> results = <String, ProbeResult>{
        'hk1': const ProbeResult(error: '连接超时'),
        'jp1': const ProbeResult(latencyMs: 60),
        'us1': const ProbeResult(latencyMs: 180),
      };
      final setupResult = await setup(
        probeResults: results,
        clock: () => now,
        probeCalls: calls,
      );
      final EngineController engine = setupResult.engine;
      // Health-style directed check: final pool pin, the
      // mirror rule's dedicated pool pin (v2 clone) and the
      // direct rule pin probed; hk1 fails twice and both
      // manual pools switch, us1 is healthy.
      final List<ManualFailoverEvent> switched =
          await engine.checkManualFailover(trigger: 'health');
      expect(switched, hasLength(2));
      expect(engine.profile.poolById('pool-main')!.selectedNodeId, 'jp1');
      final int callsAfterSwitch = calls.length;
      // Immediate re-check is debounced: no new probes.
      await engine.checkManualFailover(trigger: 'health');
      expect(calls.length, callsAfterSwitch);
      // Past the debounce but inside the switch cooldown, even a
      // now-dead replacement does not switch again.
      now = now.add(const Duration(minutes: 2));
      results['jp1'] = const ProbeResult(error: '连接超时');
      final List<ManualFailoverEvent> again = await engine.checkManualFailover(
        trigger: 'test',
        evidenceNodeIds: <String>{'jp1'},
      );
      expect(again, isEmpty);
      expect(engine.profile.poolById('pool-main')!.selectedNodeId, 'jp1');
    });

    test('direct sentinel pin never participates', () async {
      final setupResult = await setup(
        profile: _profile(poolSelected: kDirectMemberId),
        probeResults: <String, ProbeResult>{
          'hk1': const ProbeResult(latencyMs: 60),
          'jp1': const ProbeResult(latencyMs: 70),
          'us1': const ProbeResult(error: '连接超时'),
        },
      );
      final List<ManualFailoverEvent> switched =
          await setupResult.engine.checkManualFailover(trigger: 'health');
      // Only the rule pin (us1) may switch; the DIRECT pool pin
      // is left exactly as pinned.
      expect(switched.every((e) => e.scope == 'policy'), isTrue);
      expect(setupResult.engine.profile.poolById('pool-main')!.selectedNodeId,
          kDirectMemberId);
    });
  });

  group('compiler probe path', () {
    test('direct pin gets a probe user routed to the node itself', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(poolSelector: SelectorType.auto, poolSelected: null),
        <ProxyNode>[
          _node('hk1', '香港 01'),
          _node('jp1', '日本 01'),
          _node('us1', '美国 01')
        ],
      );
      final List<dynamic> inbounds = config['inbounds'] as List<dynamic>;
      final Map<dynamic, dynamic> mixed = inbounds
          .firstWhere((dynamic i) => (i as Map)['tag'] == kMixedInTag) as Map;
      final List<String> usernames = <String>[
        for (final dynamic u in mixed['users'] as List<dynamic>)
          (u as Map)['username'] as String,
      ];
      expect(usernames, contains('probe-policy-pol-rule'));
      final List<dynamic> rules =
          (config['route'] as Map)['rules'] as List<dynamic>;
      final Map<dynamic, dynamic> probeRule = rules.firstWhere(
        (dynamic r) =>
            r is Map &&
            (r['auth_user'] as List?)?.contains('probe-policy-pol-rule') ==
                true,
      ) as Map;
      expect(probeRule['outbound'], '美国 01');
      // Manual pool itself still compiles to a selector, never a
      // urltest sweep member.
      final Map<String, dynamic> manualConfig =
          compileConfig(_profile(), <ProxyNode>[
        _node('hk1', '香港 01'),
        _node('jp1', '日本 01'),
        _node('us1', '美国 01'),
      ]);
      final Map<dynamic, dynamic> poolOutbound =
          (manualConfig['outbounds'] as List<dynamic>)
              .firstWhere((dynamic o) => (o as Map)['tag'] == 'Proxy') as Map;
      expect(poolOutbound['type'], 'selector');
      expect(
        urltestPoolIds(_profile(), <ProxyNode>[
          _node('hk1', '香港 01'),
          _node('jp1', '日本 01'),
          _node('us1', '美国 01'),
        ]),
        isNot(contains('pool-main')),
      );
    });
  });

  group('shared switch row + exit card', () {
    testWidgets('switch row flips the one settings field, both ways',
        (WidgetTester tester) async {
      final AppSettings settings = AppSettings();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) =>
                  ManualFailoverSwitchRow(
                value: settings.manualFailoverEnabled,
                onChanged: (bool v) =>
                    setState(() => settings.manualFailoverEnabled = v),
              ),
            ),
          ),
        ),
      );
      expect(find.text('全局手动故障切换'), findsOneWidget);
      expect(find.textContaining('不定期测速、不因延迟切换'), findsOneWidget);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(settings.manualFailoverEnabled, isFalse);
      expect(find.textContaining('确认故障也不自动切换'), findsOneWidget);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(settings.manualFailoverEnabled, isTrue);
    });

    testWidgets('exit card shows failover status + fault explanation, screenshot',
        (WidgetTester tester) async {
      final AppController controller = AppController();
      addTearDown(controller.dispose);
      final List<ProxyNode> nodes = <ProxyNode>[
        _node('hk1', '香港 01'),
        _node('jp1', '日本 01'),
        _node('us1', '美国 01'),
      ];
      controller.state.manualNodes.addAll(nodes);
      controller.state.activeProfile = _profile(poolSelected: 'jp1');
      controller.settings.manualFailoverEvents.add(
        ManualFailoverEvent(
          at: DateTime.now().copyWith(hour: 23, minute: 52),
          scope: 'pool',
          poolId: 'pool-main',
          fromNodeId: 'hk1',
          fromNodeName: '香港 01',
          toNodeId: 'jp1',
          toNodeName: '日本 01',
          reason: '超时',
        ),
      );
      controller.setHomeCards(<String>[HomeCards.exit]);
      controller.setHomeExitCollapsed(false);
      final EngineController engine = EngineController(app: controller);
      addTearDown(engine.dispose);
      engine.setNodes(nodes);

      tester.view.physicalSize = const Size(780, 2200);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: DashboardPage(
              engine: engine,
              controller: controller,
              exits: <ExitNode>[
                for (final ProxyNode node in nodes)
                  exitNodeOf(node, sourceName: '测试订阅'),
              ],
              selectedExit: exitNodeOf(nodes[1], sourceName: '测试订阅'),
              onToggleConnection: () async {},
              onExitSelected: (ExitNode exit) {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      // 首页直接复制代理出口池卡，连操作内容共用：
      // 全局故障切换开关只留设置页；手动说明与故障切换
      // 状态合并一句，不再单列状态行。
      expect(find.byKey(const ValueKey<String>('manual-failover-switch')),
          findsNothing);
      expect(find.textContaining('手动故障切换：'), findsNothing);
      expect(
          find.textContaining('因故障已切换：原香港 01超时→现日本 01，仍为手动'), findsOneWidget);
      expect(
        find.text('手动固定，不定期测速；确认故障才换同池可用节点（故障切换已开启）。'),
        findsOneWidget,
      );
      // Golden PNG is a local visual check only (not pushed);
      // compare only where the local file exists, so CI and a
      // fresh checkout without the golden do not fail on a
      // missing file, same guard as probe_rules. Widget
      // assertions above still run everywhere.
      if (Platform.environment['CI'] != 'true' &&
          File('test/goldens/manual_failover_exit_card.png').existsSync()) {
        await expectLater(
          find.byType(DashboardPage),
          matchesGoldenFile('goldens/manual_failover_exit_card.png'),
        );
      }
    });
  });
}
