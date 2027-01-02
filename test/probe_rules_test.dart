/// 测速规则 tests: settings group renamed from 测速与省电 with
/// the connect-probe switch on top, five mode rows （自动/智能/
/// 手动/故障转移/负载均衡） each expanding to their own settings,
/// a 通用 global probe URL, and 显示与省电 split out （流量刷新/
/// 后台统计/首页动画） with core logs only in the log group. No
/// presets, badges, all-nodes timer or Unified delay. Engine:
/// connect probe only for auto/smart exits, effective interval/
/// tolerance per mode, manual live switch of the pool group
/// (direct-pin rules untouched), applyProfile live switch for
/// pool-pin-only edits (direct-pin edits reload), and one-shot
/// selection restore after a hot reload.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/settings_page.dart';

import 'temp_dir_cleanup.dart';

ProxyNode _node(String id) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true},
    );

RoutingProfile _manualProfile({String poolSelected = 'hk'}) => RoutingProfile(
      id: 'p1',
      name: '测试场景',
      finalPoolId: 'pool-main',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-main',
          name: 'Proxy',
          nodeIds: const <String>['hk', 'jp', 'us'],
          selectorType: SelectorType.manual,
          selectedNodeId: poolSelected,
        ),
      ],
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol-mirror',
          name: '兜底代理',
          flowClass: FlowClass(id: 'cls-1', name: '全部'),
          poolId: 'pool-main',
          selectorType: SelectorType.manual,
          selectedNodeId: poolSelected,
        ),
        FlowPolicy(
          id: 'pol-rule',
          name: 'AI 服务',
          flowClass: FlowClass(id: 'cls-2', name: 'AI'),
          poolId: 'pool-main',
          selectorType: SelectorType.manual,
          selectedNodeId: 'us',
        ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = MethodChannel('com.skylane.app/kernel');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final List<(String, String)> selectCalls = <(String, String)>[];
  final List<String> urlTestCalls = <String>[];
  int startCalls = 0;

  setUp(() {
    selectCalls.clear();
    urlTestCalls.clear();
    startCalls = 0;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.skylane.app/kernel_events'),
      (MethodCall call) async => null,
    );
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      final Map<dynamic, dynamic>? args =
          call.arguments as Map<dynamic, dynamic>?;
      return switch (call.method) {
        'prepareVpn' => true,
        'start' => () {
            startCalls++;
            return true;
          }(),
        'stop' => true,
        'urlTestGroup' => () {
            urlTestCalls.add('${args?['groupTag']}');
            return true;
          }(),
        'selectOutbound' => () {
            selectCalls
                .add(('${args?['groupTag']}', '${args?['outboundTag']}'));
            return true;
          }(),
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

  Future<void> waitFor(bool Function() condition, String what) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  void sendFirstFrames(EngineController engine) {
    engine.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
      uplinkBytes: 0,
      downlinkBytes: 0,
      uplinkBps: 0,
      downlinkBps: 0,
    )));
    engine.debugIngestKernelEvent(const KernelGroupsEvent(<KernelGroup>[]));
  }

  KernelGroup groupReport(String tag, String selected,
          {String type = 'selector'}) =>
      KernelGroup(
        tag: tag,
        type: type,
        selected: selected,
        items: <KernelGroupItem>[
          for (final String id in const <String>['hk', 'jp', 'us'])
            KernelGroupItem(
              tag: id,
              type: 'vless',
              urlTestDelayMs: 0,
              urlTestTimeSec: 0,
            ),
        ],
      );

  Future<(AppController, EngineController)> connectedEngine(
    RoutingProfile profile, {
    void Function(AppSettings settings)? tune,
  }) async {
    final Directory dir =
        await Directory.systemTemp.createTemp('skylane-probe-rules-');
    addTearDown(() => dir.deleteTemp());
    final AppController app = AppController(store: AppStore(directory: dir));
    addTearDown(app.dispose);
    app.state.manualNodes
        .addAll(<ProxyNode>[_node('hk'), _node('jp'), _node('us')]);
    app.state.activeProfile = profile;
    tune?.call(app.settings);
    final EngineController engine = EngineController(
      app: app,
      store: MemoryEngineStateStore(),
      rulesetBudget: const Duration(milliseconds: 50),
      exitProbeRetryDelays: const <Duration>[Duration(milliseconds: 10)],
    );
    addTearDown(engine.dispose);
    expect(await engine.connect(), isTrue);
    engine.debugIngestKernelEvent(
        const KernelStateEvent(KernelState.running, null));
    sendFirstFrames(engine);
    expect(engine.connected, isTrue);
    return (app, engine);
  }

  group('settings 测速规则 group', () {
    Future<(AppController, EngineController)> pumpSettings(
      WidgetTester tester, {
      Size size = const Size(390, 12000),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final AppController controller = AppController();
      final EngineController engine = EngineController(
        app: controller,
        store: MemoryEngineStateStore(),
        probeUrlTester: (String url) async => url.contains('unreachable')
            ? (ok: false, error: '无法连接')
            : (ok: true, error: null),
      );
      addTearDown(engine.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SettingsPage(engine: engine, controller: controller),
          ),
        ),
      );
      await tester.pump();
      return (controller, engine);
    }

    Future<void> expandGroup(WidgetTester tester, String title) async {
      await tester.ensureVisible(find.text(title).first);
      await tester.pump();
      await tester.tap(find.text(title).first);
      await tester.pump();
    }

    Future<void> tapKey(WidgetTester tester, String key) async {
      final Finder finder = find.byKey(ValueKey<String>(key));
      await tester.ensureVisible(finder);
      await tester.pump();
      await tester.tap(finder);
      await tester.pump();
    }

    testWidgets('五模式展开设定、通用网址、显示省电拆组、无预设徽标定时', (tester) async {
      final (AppController controller, _) = await pumpSettings(tester);
      final AppSettings s = controller.settings;

      expect(find.text('测速与省电'), findsNothing);
      await expandGroup(tester, '测速规则');

      // Top switch + five modes + 通用.
      expect(find.text('连接后自动测速'), findsOneWidget);
      expect(find.text('五种模式'), findsOneWidget);
      for (final String mode in const <String>[
        '自动',
        '智能',
        '手动',
        '故障转移',
        '负载均衡',
      ]) {
        expect(find.byKey(ValueKey<String>('probe-row-$mode')), findsOneWidget,
            reason: mode);
      }
      expect(find.text('通用'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('probe-row-全局测速网址')),
          findsOneWidget);
      // Deleted: preset row, badges, all-nodes timer, Unified,
      // exit timer, core logs in this group.
      for (final String gone in const <String>[
        '测速预设',
        '全部节点定时测速',
        '当前出口定时测速',
        'Unified delay',
        '内核日志',
        '均衡',
        '灵敏',
      ]) {
        expect(find.text(gone), findsNothing, reason: gone);
      }

      // Connect switch toggles the one field.
      await tester.tap(find.text('连接后自动测速'));
      await tester.pump();
      expect(s.connectProbeEnabled, isFalse);
      await tester.tap(find.text('连接后自动测速'));
      await tester.pump();
      expect(s.connectProbeEnabled, isTrue);

      // 自动： interval + tolerance.
      await tapKey(tester, 'probe-row-自动');
      expect(find.text('自动测试间隔'), findsOneWidget);
      expect(find.text('自动切换容差'), findsOneWidget);
      expect(find.text('30 秒'), findsNothing);
      await tapKey(tester, 'probe-option-自动测试间隔-5');
      await tapKey(tester, 'probe-option-自动切换容差-100');
      expect(s.urltestIntervalMinutes, 5);
      expect(s.urltestToleranceMs, 100);

      // 智能： own interval + tolerance.
      await tapKey(tester, 'probe-row-智能');
      await tapKey(tester, 'probe-option-智能测试间隔-180');
      await tapKey(tester, 'probe-option-智能切换容差-200');
      expect(s.smartUrltestIntervalSeconds, 180);
      expect(s.smartUrltestToleranceMs, 200);

      // 手动： fault switch only.
      await tapKey(tester, 'probe-row-手动');
      expect(find.byKey(const ValueKey<String>('manual-failover-switch')),
          findsOneWidget);
      await tapKey(tester, 'manual-failover-switch');
      expect(s.manualFailoverEnabled, isFalse);

      // 故障转移： check interval only.
      await tapKey(tester, 'probe-row-故障转移');
      await tapKey(tester, 'probe-option-故障转移检查间隔-300');
      expect(s.failoverCheckIntervalSeconds, 300);
      expect(find.text('故障转移切换容差'), findsNothing);

      // 负载均衡： check interval + tolerance.
      await tapKey(tester, 'probe-row-负载均衡');
      await tapKey(tester, 'probe-option-负载均衡检查间隔-600');
      await tapKey(tester, 'probe-option-负载均衡切换容差-0');
      expect(s.loadBalanceCheckIntervalSeconds, 600);
      expect(s.loadBalanceToleranceMs, 0);

      // 通用全局测速网址： preset dropdown fills the field,
      // save tests reachability first — unreachable is shown
      // and not saved, reachable saves, restore default works.
      await tapKey(tester, 'probe-row-全局测速网址');
      await tapKey(tester, 'probe-url-presets');
      await tester.pumpAndSettle();
      // Only https 204 presets: the msft https / captive.apple
      // presets saved direct but failed through nodes.
      expect(find.textContaining('msftconnecttest'), findsNothing);
      expect(find.textContaining('captive.apple'), findsNothing);
      await tester.tap(find.text('https://www.google.com/generate_204'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
                find.byKey(const ValueKey<String>('probe-url-field')))
            .controller!
            .text,
        'https://www.google.com/generate_204',
      );
      await tester.enterText(
          find.byKey(const ValueKey<String>('probe-url-field')), 'not a url');
      await tapKey(tester, 'probe-url-save');
      expect(find.textContaining('未保存'), findsOneWidget);
      expect(s.probeUrl, kDefaultProbeUrl);
      await tester.enterText(
          find.byKey(const ValueKey<String>('probe-url-field')),
          'https://unreachable.example.com/generate_204');
      await tapKey(tester, 'probe-url-save');
      await tester.pump();
      expect(find.textContaining('测不通（无法连接）'), findsOneWidget);
      expect(s.probeUrl, kDefaultProbeUrl, reason: '测不通不保存');
      await tester.enterText(
          find.byKey(const ValueKey<String>('probe-url-field')),
          'https://example.com/generate_204');
      await tapKey(tester, 'probe-url-save');
      await tester.pump();
      expect(find.textContaining('已测通并保存'), findsOneWidget);
      expect(s.probeUrl, 'https://example.com/generate_204');
      await tapKey(tester, 'probe-url-restore-default');
      expect(s.probeUrl, kDefaultProbeUrl);
      // Restore-default skips the reachability gate and says so.
      expect(find.textContaining('已恢复默认网址（未测通'), findsOneWidget);

      // 一键应用 / 清空 / 定时应用 controls live under the URL.
      expect(find.byKey(const ValueKey<String>('probe-url-apply-all')),
          findsOneWidget);
      expect(find.byKey(const ValueKey<String>('probe-url-clear-all')),
          findsOneWidget);
      // First enable is due immediately (never applied): it asks
      // first, spelling out the overwrite/pin counts.
      await tapKey(tester, 'probe-url-schedule-7');
      await tester.pumpAndSettle();
      expect(find.textContaining('并立即应用'), findsWidgets);
      expect(find.textContaining('写死跟随全局'), findsWidgets);
      await tapKey(tester, 'probe-url-schedule-confirm');
      await tester.pumpAndSettle();
      expect(find.textContaining('上次应用'), findsOneWidget);

      // 显示与省电 holds refresh/background/animation.
      await expandGroup(tester, '显示与省电');
      for (final String row in const <String>['流量刷新', '后台流量统计', '首页动画']) {
        expect(find.byKey(ValueKey<String>('probe-row-$row')), findsOneWidget,
            reason: row);
      }
      await tapKey(tester, 'probe-row-流量刷新');
      await tapKey(tester, 'probe-option-流量刷新-5');
      expect(s.trafficRefreshSeconds, 5);

      // Core logs live only in the log group.
      await expandGroup(tester, '日志与级别');
      expect(find.text('详细内核日志'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('搜索测速网址定位展开通用行', (tester) async {
      await pumpSettings(tester);
      await tester.enterText(find.byType(TextField).first, '测速网址');
      await tester.pump();
      final Finder result =
          find.byKey(const ValueKey<String>('settings-locate-全局测速网址'));
      expect(result, findsOneWidget);
      await tester.tap(result);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey<String>('probe-url-field')),
          findsOneWidget);
    });

    testWidgets('golden: 测速规则展开（自动展开）', (tester) async {
      await pumpSettings(tester, size: const Size(390, 1700));
      await expandGroup(tester, '测速规则');
      await tapKey(tester, 'probe-row-自动');
      await tester.pump(const Duration(milliseconds: 300));
      // Golden PNG is a local visual check only (not pushed):
      // compare only where the local file exists, so the CI
      // hard gate (which runs this file; only screenshot/
      // app_picker files are excluded) and a fresh checkout
      // without the golden do not fail on a missing file.
      if (Platform.environment['CI'] != 'true' &&
          File('test/goldens/probe_rules_expanded.png').existsSync()) {
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/probe_rules_expanded.png'),
        );
      }
    });
  });

  group('engine 测速规则', () {
    test('compileOptions carries the new fields', () async {
      final (_, EngineController engine) = await connectedEngine(
        _manualProfile(),
        tune: (AppSettings s) => s
          ..smartUrltestIntervalSeconds = 180
          ..smartUrltestToleranceMs = 200
          ..loadBalanceCheckIntervalSeconds = 300
          ..loadBalanceToleranceMs = 80
          ..probeUrl = 'https://example.com/generate_204',
      );
      final options = engine.compileOptions;
      expect(options.smartUrltestIntervalSeconds, 180);
      expect(options.smartUrltestToleranceMs, 200);
      expect(options.loadBalanceCheckIntervalSeconds, 300);
      expect(options.loadBalanceToleranceMs, 80);
      expect(options.probeUrl, 'https://example.com/generate_204');
    });

    test('effective interval/tolerance follow the mode fields', () async {
      final (_, EngineController engine) = await connectedEngine(
        _manualProfile(),
        tune: (AppSettings s) => s
          ..urltestIntervalMinutes = 10
          ..urltestToleranceMs = 30
          ..smartUrltestIntervalSeconds = 180
          ..smartUrltestToleranceMs = 200
          ..failoverCheckIntervalSeconds = 90
          ..loadBalanceCheckIntervalSeconds = 240
          ..loadBalanceToleranceMs = 80,
      );
      ExitPool pool(SelectorType type) => ExitPool(
            id: 'pool-${type.name}',
            name: type.name,
            nodeIds: const <String>['hk'],
            selectorType: type,
          );
      expect(engine.poolProbeTiming(pool(SelectorType.auto)).interval,
          const Duration(minutes: 10));
      expect(engine.effectivePoolToleranceMs(pool(SelectorType.auto)), 30);
      expect(engine.poolProbeTiming(pool(SelectorType.smart)).interval,
          const Duration(seconds: 180));
      expect(engine.effectivePoolToleranceMs(pool(SelectorType.smart)), 200);
      expect(engine.poolProbeTiming(pool(SelectorType.failover)).interval,
          const Duration(seconds: 90));
      expect(engine.effectivePoolToleranceMs(pool(SelectorType.failover)), 0);
      expect(engine.poolProbeTiming(pool(SelectorType.loadBalance)).interval,
          const Duration(seconds: 240));
      expect(
          engine.effectivePoolToleranceMs(pool(SelectorType.loadBalance)), 80);
    });

    test('connect probe: manual exit not probed, auto exit probed', () async {
      await connectedEngine(_manualProfile());
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(urlTestCalls, isEmpty, reason: '手动池连接后不自动测');

      final RoutingProfile autoProfile = _manualProfile().copyWith(
        pools: <ExitPool>[
          _manualProfile().pools.single.copyWith(
                selectorType: SelectorType.auto,
                clearSelectedNodeId: true,
              ),
        ],
        policies: const <FlowPolicy>[],
      );
      await connectedEngine(autoProfile);
      await waitFor(() => urlTestCalls.contains('Proxy'), 'auto connect probe');
    });

    test('manual pool switch live-switches pool, keeps direct pin', () async {
      final (_, EngineController engine) =
          await connectedEngine(_manualProfile());
      final int startsBefore = startCalls;
      engine.setPoolSelector('pool-main',
          selectorType: SelectorType.manual, selectedNodeId: 'jp');
      await waitFor(() => selectCalls.isNotEmpty, 'live switch calls');
      expect(selectCalls, contains(('Proxy', 'jp')));
      // AI 服务 is a direct pin (us): no selector group exists
      // for it and a pool switch must not overwrite it.
      expect(selectCalls.where((c) => c.$1.contains('·')), isEmpty,
          reason: '直达 pin 无组可切、不被池切换覆盖');
      expect(
          engine.profile.policies
              .firstWhere((p) => p.id == 'pol-rule')
              .selectedNodeId,
          'us');
      expect(startCalls, startsBefore, reason: '活切换不重载');
      expect(engine.profile.poolById('pool-main')!.selectedNodeId, 'jp');
    });

    test('applyProfile pool-pin-only live-switches, direct edit reloads',
        () async {
      final (_, EngineController engine) =
          await connectedEngine(_manualProfile());
      final int startsBefore = startCalls;
      // Only the pool group pin moves (mirror rule follows the
      // pool, direct rule untouched): live switch, no reload.
      engine.applyProfile(engine.profile.copyWith(
        pools: <ExitPool>[
          for (final ExitPool pool in engine.profile.pools)
            pool.id == 'pool-main' ? pool.copyWith(selectedNodeId: 'jp') : pool,
        ],
      ));
      await waitFor(() => selectCalls.isNotEmpty, 'applyProfile live switch');
      expect(selectCalls, contains(('Proxy', 'jp')));
      expect(startCalls, startsBefore, reason: '仅池 pin 变化不重载');

      // A direct-pin edit has no group to switch: reload.
      engine.applyProfile(engine.profile.copyWith(
        policies: <FlowPolicy>[
          for (final FlowPolicy p in engine.profile.policies)
            if (p.id == 'pol-rule') p.copyWith(selectedNodeId: 'hk') else p,
        ],
      ));
      await waitFor(() => startCalls > startsBefore, 'direct pin reload');
    });

    test('reload restores selections once on first groups report', () async {
      final (_, EngineController engine) =
          await connectedEngine(_manualProfile());
      // Kernel currently selects hk in the pool group.
      engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        groupReport('Proxy', 'hk'),
      ]));
      final int startsBefore = startCalls;
      engine.applyProfile(engine.profile.copyWith(name: '改名场景'));
      await waitFor(() => startCalls > startsBefore, 'reload dispatched');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      selectCalls.clear();
      // Reload reset the group to jp; first report restores.
      engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        groupReport('Proxy', 'jp'),
      ]));
      await waitFor(() => selectCalls.isNotEmpty, 'selection restore');
      expect(selectCalls, contains(('Proxy', 'hk')));
      // One-shot: a later report does not restore again.
      selectCalls.clear();
      engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        groupReport('Proxy', 'jp'),
      ]));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(selectCalls, isEmpty, reason: 'pending 一次性防循环');
    });

    test('reload restore skips urltest groups, selector still restores',
        () async {
      final (_, EngineController engine) =
          await connectedEngine(_manualProfile());
      // Pre-reload picks: selector pool on hk, urltest group on hk.
      engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        groupReport('Proxy', 'hk'),
        groupReport('Auto', 'hk', type: 'urltest'),
      ]));
      final int startsBefore = startCalls;
      engine.applyProfile(engine.profile.copyWith(name: '改名场景'));
      await waitFor(() => startCalls > startsBefore, 'reload dispatched');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      selectCalls.clear();
      // Reload reset both groups to jp; only the selector group
      // may be restored — urltest rejects selectOutbound natively,
      // so issuing it would just spam a failure log every reload.
      engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        groupReport('Proxy', 'jp'),
        groupReport('Auto', 'jp', type: 'urltest'),
      ]));
      await waitFor(() => selectCalls.isNotEmpty, 'selection restore');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(selectCalls, <(String, String)>[('Proxy', 'hk')],
          reason: 'urltest 组不发恢复请求，selector 正常恢复');
    });

    test('reload restore never overwrites a new manual pick', () async {
      final (_, EngineController engine) =
          await connectedEngine(_manualProfile());
      engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        groupReport('Proxy', 'hk'),
      ]));
      final int startsBefore = startCalls;
      // Reload carries a new manual pick (us) plus a rename, so
      // it really reloads; the hk snapshot must not come back.
      engine.applyProfile(
          _manualProfile(poolSelected: 'us').copyWith(name: '改名场景'));
      await waitFor(() => startCalls > startsBefore, 'reload dispatched');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      selectCalls.clear();
      engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        groupReport('Proxy', 'jp'),
      ]));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(selectCalls.where((c) => c.$1 == 'Proxy'), isEmpty,
          reason: '新配置手动 selected 为准');
    });
    test('pool probe URL precedence, apply-all and clear counts', () async {
      final RoutingProfile profile = RoutingProfile(
        id: 'p-url',
        name: '网址场景',
        finalPoolId: 'pool-a',
        pools: <ExitPool>[
          ExitPool(
            id: 'pool-a',
            name: 'A',
            nodeIds: const <String>['hk'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'hk',
            urltestUrl: 'https://pool.example.com/generate_204',
          ),
          ExitPool(
            id: 'pool-b',
            name: 'B',
            nodeIds: const <String>['jp'],
            selectorType: SelectorType.auto,
            urltestUrl: kDefaultProbeUrl,
          ),
          ExitPool(
            id: 'pool-c',
            name: 'C',
            nodeIds: const <String>['us'],
            selectorType: SelectorType.smart,
          ),
        ],
      );
      final (_, EngineController engine) = await connectedEngine(profile);
      // Baseline pools never produce new-pool diffs.
      expect(engine.pendingPoolProbeUrlDiffs, isEmpty);
      expect(engine.effectiveProbeUrlForPool(engine.profile.pools[0]),
          'https://pool.example.com/generate_204',
          reason: '池网址优先');
      expect(engine.effectiveProbeUrlForPool(engine.profile.pools[2]),
          kDefaultProbeUrl,
          reason: '空跟随全局');
      final preview = engine.probeUrlApplyPreview;
      expect(preview.willCover, 2);
      expect(preview.overwriteOwn, 1);
      expect(preview.pinFollowing, 1);
      expect(preview.alreadySame, 1);
      final result = engine.applyGlobalProbeUrlToAllPools();
      expect(result.covered, 2);
      expect(result.overwrittenOwn, 1);
      expect(result.pinnedFollowing, 1);
      expect(result.alreadySame, 1);
      expect(
        engine.profile.pools.every((p) => p.urltestUrl == kDefaultProbeUrl),
        isTrue,
      );
      expect(engine.probeUrlLastAppliedAt, isNotNull);
      expect(engine.clearPoolProbeUrls(), 3);
      expect(
        engine.profile.pools.every((p) => (p.urltestUrl ?? '').isEmpty),
        isTrue,
      );
    });

    test('scheduled apply runs when due and persists interval/last', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-probe-schedule-');
      addTearDown(() => dir.deleteTemp());
      final AppController app = AppController(store: AppStore(directory: dir));
      addTearDown(app.dispose);
      app.state.manualNodes.add(_node('hk'));
      app.state.activeProfile = _manualProfile().copyWith(
        pools: <ExitPool>[
          _manualProfile().pools.single.copyWith(
                urltestUrl: 'https://pool.example.com/generate_204',
              ),
        ],
      );
      final MemoryEngineStateStore store = MemoryEngineStateStore();
      final EngineController engine = EngineController(app: app, store: store);
      addTearDown(engine.dispose);
      await engine.load();
      engine.setProbeUrlApplyIntervalDays(1);
      await waitFor(
        () =>
            engine.profile.poolById('pool-main')!.urltestUrl ==
            kDefaultProbeUrl,
        'scheduled apply',
      );
      expect(engine.probeUrlLastAppliedAt, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // A fresh engine over the same store restores both.
      final EngineController restored =
          EngineController(app: app, store: store);
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.probeUrlApplyIntervalDays, 1);
      expect(restored.probeUrlLastAppliedAt, isNotNull);
    });

    test('new pool with differing URL yields a resolvable diff', () async {
      final (_, EngineController engine) =
          await connectedEngine(_manualProfile());
      expect(engine.pendingPoolProbeUrlDiffs, isEmpty);
      final RoutingProfile withNewPool = engine.profile.copyWith(
        pools: <ExitPool>[
          ...engine.profile.pools,
          ExitPool(
            id: 'pool-new',
            name: '新池',
            nodeIds: const <String>['jp'],
            selectorType: SelectorType.auto,
            urltestUrl: 'https://new.example.com/generate_204',
          ),
        ],
      );
      engine.applyProfile(withNewPool);
      expect(engine.pendingPoolProbeUrlDiffs, hasLength(1));
      final diff = engine.pendingPoolProbeUrlDiffs.single;
      expect(diff.poolId, 'pool-new');
      expect(diff.poolUrl, 'https://new.example.com/generate_204');
      expect(diff.globalUrl, kDefaultProbeUrl);
      // Skip keeps the pool URL; nothing silently overwritten.
      engine.resolvePoolProbeUrlDiff('pool-new', overwrite: false);
      expect(engine.pendingPoolProbeUrlDiffs, isEmpty);
      expect(engine.profile.poolById('pool-new')!.urltestUrl,
          'https://new.example.com/generate_204');
      // Another new pool, resolved by overwriting with global.
      engine.applyProfile(engine.profile.copyWith(
        pools: <ExitPool>[
          ...engine.profile.pools,
          ExitPool(
            id: 'pool-new-2',
            name: '新池二',
            nodeIds: const <String>['us'],
            selectorType: SelectorType.auto,
            urltestUrl: 'https://new2.example.com/generate_204',
          ),
        ],
      ));
      expect(engine.pendingPoolProbeUrlDiffs, hasLength(1));
      engine.resolvePoolProbeUrlDiff('pool-new-2', overwrite: true);
      expect(engine.pendingPoolProbeUrlDiffs, isEmpty);
      expect(
          engine.profile.poolById('pool-new-2')!.urltestUrl, kDefaultProbeUrl);
    });
  });
}
