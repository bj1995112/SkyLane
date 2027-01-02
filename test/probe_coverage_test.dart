/// Probe coverage batch: onOpen waits for first frames and
/// retries refusals (generation marked only on acceptance —
/// covered in kernel_not_ready_defense_test), node-level ledger
/// expiry (a pool is due when any member entry is missing /
/// expired;补测 probes only the expired members, never the
/// whole pool — no 75%-coverage stamp), unmeasured members keep
/// a pool due, picker-open补测 for auto pools, _onGroups
/// write-back when the shared store has no record,
/// NodePickerList live refresh, and the manual 测速本池 sweep +
/// button.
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
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/widgets/node_picker.dart';
import 'package:skylane/ui/widgets/pool_expansion_panel.dart';
import 'temp_dir_cleanup.dart';

ProxyNode node(String id) => ProxyNode(
      id: id,
      name: id.toUpperCase(),
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.skylane.app/kernel');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  var urlTestCalls = 0;
  final List<String> urlTestTags = <String>[];
  setUp(() {
    urlTestCalls = 0;
    urlTestTags.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'prepareVpn' => true,
        'start' => true,
        'stop' => true,
        'urlTestGroup' => () {
            urlTestCalls++;
            final args = call.arguments as Map<dynamic, dynamic>?;
            urlTestTags.add('${args?['groupTag']}');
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
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('timed out waiting for $what');
      }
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

  KernelGroup groupReport(
    String tag,
    Map<String, (int delayMs, int timeSec)> items,
  ) =>
      KernelGroup(
        tag: tag,
        type: 'urltest',
        selected: items.keys.first,
        items: <KernelGroupItem>[
          for (final MapEntry<String, (int, int)> e in items.entries)
            KernelGroupItem(
              tag: e.key,
              type: 'vless',
              urlTestDelayMs: e.value.$1,
              urlTestTimeSec: e.value.$2,
            ),
        ],
      );

  Future<(AppController, EngineController)> connectedEngine(
    List<ProxyNode> nodes,
    List<ExitPool> pools, {
    String finalPoolId = 'pool-a',
    NodeBatchProbe? nodeBatchProbe,
    NodeUrlProbe? nodeUrlProbe,
  }) async {
    final dir = await Directory.systemTemp.createTemp('skylane-coverage');
    addTearDown(() => dir.deleteTemp());
    final app = AppController(store: AppStore(directory: dir));
    addTearDown(app.dispose);
    app.state.manualNodes.addAll(nodes);
    final engine = EngineController(
      app: app,
      store: MemoryEngineStateStore(),
      rulesetBudget: const Duration(milliseconds: 50),
      exitProbeRetryDelays: const <Duration>[Duration(milliseconds: 10)],
      nodeBatchProbe: nodeBatchProbe,
      // Default: per-node补测 path unavailable (whole-group
      // fallback), so no test fires a real HttpClient through
      // the mixed port. Node-level tests inject a recording
      // probe and assert exactly which members were补测ed.
      nodeUrlProbe: nodeUrlProbe ?? (node, url) async => null,
    );
    addTearDown(engine.dispose);
    await Future<void>.delayed(Duration.zero);
    engine.setProfile(engine.profile.copyWith(
      pools: pools,
      finalPoolId: finalPoolId,
    ));
    expect(await engine.connect(), isTrue);
    engine.debugIngestKernelEvent(
        const KernelStateEvent(KernelState.running, null));
    sendFirstFrames(engine);
    return (app, engine);
  }

  void foregroundReturn(EngineController engine) {
    engine.setAppForeground(false);
    engine.setAppForeground(true);
  }

  test('ledger stamps only on coverage: one fresh member stays due', () async {
    final List<String> probed = <String>[];
    final (app, engine) = await connectedEngine(
      <ProxyNode>[node('hk1'), node('hk2'), node('hk3'), node('hk4')],
      <ExitPool>[
        ExitPool(
          id: 'pool-a',
          name: 'PoolA',
          nodeIds: <String>['hk1', 'hk2', 'hk3', 'hk4'],
        ),
      ],
      nodeUrlProbe: (ProxyNode n, String url) async {
        probed.add(n.id);
        return const ProbeResult(latencyMs: 80);
      },
    );
    app.recordLatencies(
        <String, int?>{'hk1': 100, 'hk2': 100, 'hk3': 100, 'hk4': 100});
    await waitFor(() => urlTestCalls >= 1, 'onOpen probe');
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // Partial round: only hk1 fresh, the rest an hour old.
    // Node-level expiry: one fresh member does not make the
    // pool fresh — the pool stays due (next probe in the past).
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      groupReport('PoolA', <String, (int, int)>{
        'HK1': (90, nowSec),
        'HK2': (100, nowSec - 3600),
        'HK3': (100, nowSec - 3600),
        'HK4': (100, nowSec - 3600),
      }),
    ]));
    final ExitPool poolA = engine.profile.poolById('pool-a')!;
    expect(
      engine.poolProbeTiming(poolA).nextProbeAt!.isAfter(DateTime.now()),
      isFalse,
      reason: 'one fresh member: pool still due, not stamped fresh',
    );

    // 3/4 fresh: the old 75%-coverage stamp is gone. A
    // foreground return补测s only the expired member (hk4);
    // fresh members are not re-probed and no whole-group
    // urlTestGroup trigger fires.
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      groupReport('PoolA', <String, (int, int)>{
        'HK1': (90, nowSec),
        'HK2': (95, nowSec),
        'HK3': (98, nowSec),
        'HK4': (100, nowSec - 3600),
      }),
    ]));
    final int before = urlTestCalls;
    foregroundReturn(engine);
    await waitFor(() => probed.isNotEmpty, 'expired member补测');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(probed, <String>['hk4'],
        reason: 'only the expired node is补测ed, fresh nodes untouched');
    expect(urlTestCalls, before, reason: 'no whole-pool group trigger');

    //补测 landed in the node ledger: every member fresh now,
    // returns go quiet and next probe is in the future.
    expect(
      engine.poolProbeTiming(poolA).nextProbeAt!.isAfter(DateTime.now()),
      isTrue,
      reason: 'all members fresh: not due, must not read 已到期',
    );
    foregroundReturn(engine);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(probed, <String>['hk4'], reason: 'fresh pool: no re-probe');
    expect(urlTestCalls, before);
  });

  test('unmeasured member keeps pool due despite coverage stamp', () async {
    final List<String> probed = <String>[];
    final (app, engine) = await connectedEngine(
      <ProxyNode>[node('hk1'), node('hk2'), node('hk3'), node('hk4')],
      <ExitPool>[
        ExitPool(
          id: 'pool-a',
          name: 'PoolA',
          nodeIds: <String>['hk1', 'hk2', 'hk3', 'hk4'],
        ),
      ],
      nodeUrlProbe: (ProxyNode n, String url) async {
        probed.add(n.id);
        return const ProbeResult(latencyMs: 80);
      },
    );
    app.recordLatencies(<String, int?>{'hk1': 100, 'hk2': 100, 'hk3': 100});
    await waitFor(() => urlTestCalls >= 1, 'onOpen probe');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // hk1-hk3 fresh in the ledger, hk4 never measured: no
    // coverage stamp can cover hk4, the pool stays due and a
    // foreground return补测s hk4 alone.
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      groupReport('PoolA', <String, (int, int)>{
        'HK1': (90, nowSec),
        'HK2': (95, nowSec),
        'HK3': (98, nowSec),
      }),
    ]));
    expect(engine.poolHasUnmeasuredMember(engine.profile.pools.first), isTrue);
    final int before = urlTestCalls;
    foregroundReturn(engine);
    await waitFor(() => probed.isNotEmpty, 'unmeasured member补测');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(probed, <String>['hk4'], reason: 'only the unmeasured node is补测ed');
    expect(urlTestCalls, before, reason: 'no whole-pool group trigger');
    expect(app.latencyOf('hk4')?.latencyMs, 80);
    expect(engine.poolHasUnmeasuredMember(engine.profile.pools.first), isFalse);

    // All measured + fresh in the ledger: returns go quiet.
    foregroundReturn(engine);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(probed, <String>['hk4'], reason: 'all measured + fresh = quiet');
    expect(urlTestCalls, before);
  });

  test('_onGroups writes back when shared store has no record', () async {
    final (app, engine) = await connectedEngine(
      <ProxyNode>[node('hk1'), node('hk2')],
      <ExitPool>[
        ExitPool(id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1', 'hk2']),
      ],
    );
    await waitFor(() => urlTestCalls >= 1, 'onOpen probe');
    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      groupReport('PoolA', <String, (int, int)>{'HK1': (88, nowSec)}),
    ]));
    expect(app.latencyOf('hk1')?.latencyMs, 88);
    // Record lost (cleared / never landed): the same delay must
    // write again even though the in-memory delay is unchanged.
    app.state.nodeLatencies.remove('hk1');
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      groupReport('PoolA', <String, (int, int)>{'HK1': (88, nowSec + 60)}),
    ]));
    expect(app.latencyOf('hk1')?.latencyMs, 88,
        reason: 'no-record write-back, not suppressed by in-memory delay');
    // Failure with no record also lands (not 未测速 forever).
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      groupReport('PoolA', <String, (int, int)>{'HK2': (0, nowSec + 60)}),
    ]));
    expect(app.latencyOf('hk2'), isNotNull);
    expect(app.latencyOf('hk2')?.ok, isFalse);
  });

  test('picker-open补测: auto + unmeasured only, debounced', () async {
    final List<String> probed = <String>[];
    final (app, engine) = await connectedEngine(
      <ProxyNode>[node('hk1'), node('hk2')],
      <ExitPool>[
        ExitPool(id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1', 'hk2']),
        ExitPool(
          id: 'pool-m',
          name: 'PoolM',
          nodeIds: <String>['hk1', 'hk2'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'hk1',
        ),
      ],
      nodeUrlProbe: (ProxyNode n, String url) async {
        probed.add(n.id);
        return const ProbeResult(latencyMs: 80);
      },
    );
    app.recordLatencies(<String, int?>{'hk1': 100});
    await waitFor(() => urlTestCalls >= 1, 'onOpen probe');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    // hk1 fresh in the node ledger at this pool's URL; hk2
    // still unmeasured. Picker-open补测 must probe hk2 only.
    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      groupReport('PoolA', <String, (int, int)>{'HK1': (90, nowSec)}),
    ]));
    final int before = urlTestCalls;
    expect(engine.maybeProbePoolOnPickerOpen('pool-m'), isFalse,
        reason: 'manual pool never auto-probes');
    expect(engine.maybeProbePoolOnPickerOpen('pool-a'), isTrue,
        reason: 'auto pool with unmeasured member sweeps on open');
    expect(engine.maybeProbePoolOnPickerOpen('pool-a'), isFalse,
        reason: 'in-flight / debounce coalesces reopen');
    await waitFor(() => probed.isNotEmpty, 'picker补测 fired');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(probed, <String>['hk2'],
        reason: 'only the unmeasured node is补测ed, fresh hk1 untouched');
    expect(urlTestCalls, before, reason: 'no whole-pool group trigger');
    expect(app.latencyOf('hk2')?.latencyMs, 80);
    // Complete: every member measured, no补测 on reopen.
    expect(engine.poolHasUnmeasuredMember(engine.profile.poolById('pool-a')!),
        isFalse);
    expect(engine.maybeProbePoolOnPickerOpen('pool-a'), isFalse,
        reason: 'all measured: no补测');
  });

  test('manualProbePool: borrowed urltest + TCP remainder, pin unmoved',
      () async {
    final (app, engine) = await connectedEngine(
      <ProxyNode>[node('hk1'), node('hk2'), node('hk3')],
      <ExitPool>[
        ExitPool(id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1']),
        ExitPool(
          id: 'pool-m',
          name: 'PoolM',
          nodeIds: <String>['hk1', 'hk2', 'hk3'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'hk2',
        ),
      ],
      nodeBatchProbe: (List<ProxyNode> nodes) async => <String, ProbeResult>{
        for (final ProxyNode n in nodes)
          n.id: n.id == 'hk2'
              ? const ProbeResult(latencyMs: 70)
              : const ProbeResult(error: '连接超时'),
      },
    );
    await waitFor(() => urlTestCalls >= 1, 'onOpen probe');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final Future<PoolProbeSummary> run = engine.manualProbePool('pool-m');
    await waitFor(() => urlTestTags.contains('PoolA'), 'borrowed sweep');
    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      groupReport('PoolA', <String, (int, int)>{'HK1': (50, nowSec)}),
    ]));
    final PoolProbeSummary summary = await run;
    expect(summary.total, 3);
    expect(summary.measured, 3);
    expect(summary.ok, 2);
    expect(summary.viaUrltest, isTrue);
    expect(summary.viaTcp, isTrue);
    expect(summary.fastestMs, 50);
    expect(app.latencyOf('hk1')?.latencyMs, 50);
    expect(app.latencyOf('hk2')?.latencyMs, 70);
    expect(app.latencyOf('hk3')?.ok, isFalse);
    // Manual口径： the pin never moves for latency.
    expect(engine.profile.poolById('pool-m')?.selectedNodeId, 'hk2');
    expect(
        engine.profile.poolById('pool-m')?.selectorType, SelectorType.manual);
  });

  testWidgets('NodePickerList live refresh + 测速本池 button',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    addTearDown(controller.dispose);
    ExitNode exit(String id, String name) => ExitNode(
          id: id,
          name: name,
          regionCode: 'HK',
          regionName: '中国香港',
          city: '',
          protocol: 'VLESS',
          latencyMs: 0,
          jitterMs: 0,
          lossPercent: 0,
          score: 0,
          loadPercent: 0,
          uptimePercent: 0,
          downloadMbps: 0,
          uploadMbps: 0,
          exitIp: '',
          sourceName: '手动添加',
        );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: NodePickerList(
            nodes: <ExitNode>[exit('hk1', 'HK 01'), exit('hk2', 'HK 02')],
            selectedId: 'hk1',
            controller: controller,
            poolId: 'pool-m',
            poolName: 'PoolM',
            onSelected: (_) {},
            onProbePool: () async {
              controller.recordLatencies(<String, int?>{'hk1': 66});
              return '测速完成';
            },
            probePoolNote: '手动固定不自动测速；点「测速本池」手动测一轮，不会切换当前节点。',
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey<String>('node-template-probe')),
        findsOneWidget);
    expect(find.textContaining('手动固定不自动测速'), findsOneWidget);
    // 延迟 line of the node scroll queue （协议/延迟 first two).
    expect(find.textContaining('延迟  未测速'), findsWidgets);

    // External sweep lands while open: row refreshes in place.
    controller.recordLatencies(<String, int?>{'hk2': 42});
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('延迟  42 ms'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('node-template-probe')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('延迟  66 ms'), findsWidgets);
    expect(find.text('测速完成'), findsOneWidget);
  });

  testWidgets('runPoolSpeedTest manual pool works disconnected via TCP',
      (WidgetTester tester) async {
    final app = AppController();
    addTearDown(app.dispose);
    app.state.manualNodes.addAll(<ProxyNode>[node('hk1'), node('hk2')]);
    final engine = EngineController(
      app: app,
      store: MemoryEngineStateStore(),
      nodeBatchProbe: (List<ProxyNode> nodes) async => <String, ProbeResult>{
        for (final ProxyNode n in nodes) n.id: const ProbeResult(latencyMs: 55),
      },
    );
    addTearDown(engine.dispose);
    engine.setProfile(engine.profile.copyWith(
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-m',
          name: 'PoolM',
          nodeIds: <String>['hk1', 'hk2'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'hk1',
        ),
      ],
      finalPoolId: 'pool-m',
    ));
    ExitNode exit(String id) => ExitNode(
          id: id,
          name: id.toUpperCase(),
          regionCode: 'HK',
          regionName: '中国香港',
          city: '',
          protocol: 'VLESS',
          latencyMs: 0,
          jitterMs: 0,
          lossPercent: 0,
          score: 0,
          loadPercent: 0,
          uptimePercent: 0,
          downloadMbps: 0,
          uploadMbps: 0,
          exitIp: '',
          sourceName: '手动添加',
        );
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(builder: (BuildContext context) {
            captured = context;
            return const SizedBox.shrink();
          }),
        ),
      ),
    );
    await runPoolSpeedTest(
      captured,
      controller: app,
      engine: engine,
      targets: <ExitNode>[exit('hk1'), exit('hk2')],
      scopeLabel: '本组',
      poolId: 'pool-m',
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(app.latencyOf('hk1')?.latencyMs, 55);
    expect(find.textContaining('测速完成'), findsOneWidget);
  });
}
