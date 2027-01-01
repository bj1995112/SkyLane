/// Due-probe scheduler batch: the app-side tick that due-checks
/// every urltest pool while running (kernel urltest goes idle
/// without traffic, so a no-traffic auto pool otherwise never
/// re-probes), foreground-return补测 of all due pools (not
/// gated by 连接后自动测速）, dispatch backoff so a
/// coverage-short pool does not re-probe every tick, manual /
/// chain exclusion, all-failed suppression, global node+URL
/// ledger referencing (already-measured results are cited by
/// sharing pools, manual 测速 alone forces), coalescing with a
/// manual sweep, scheduler start/stop lifecycle, and the home
/// traffic fast lane (dashboard visible + connected -> 1 s
/// notify/sample).
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/platform/kernel_channel.dart';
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

  final List<String> urlTestTags = <String>[];
  // Fake clock for the engine; starts at real now so group
  // report timestamps (real seconds) line up with it, then
  // tests advance it past pool intervals deterministically.
  late DateTime now;
  void advance(Duration d) => now = now.add(d);

  setUp(() {
    urlTestTags.clear();
    now = DateTime.now();
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'prepareVpn' => true,
        'start' => true,
        'stop' => true,
        'urlTestGroup' => () {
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

  int tagCount(String tag) => urlTestTags.where((String t) => t == tag).length;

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

  /// Full-coverage fresh report for [tag]'s members, stamped at
  /// real now (the fake clock's start): stamps the pool ledger
  /// and completes any sweep round waiting on those members.
  void reportFresh(EngineController engine, String tag, List<String> ids) {
    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      groupReport(tag, <String, (int, int)>{
        for (final String id in ids) id.toUpperCase(): (90, nowSec),
      }),
    ]));
  }

  Future<(AppController, EngineController)> connectedEngine(
    List<ProxyNode> nodes,
    List<ExitPool> pools, {
    String finalPoolId = 'pool-a',
    void Function(AppSettings settings)? tweakSettings,
    Duration probeSchedulerTick = const Duration(seconds: 45),
    bool autoDispose = true,
    NodeUrlProbe? nodeUrlProbe,
  }) async {
    final dir = await Directory.systemTemp.createTemp('skylane-scheduler');
    addTearDown(() => dir.deleteTemp());
    final app = AppController(store: AppStore(directory: dir));
    addTearDown(app.dispose);
    tweakSettings?.call(app.settings);
    app.state.manualNodes.addAll(nodes);
    app.recordLatencies(<String, int?>{
      for (final ProxyNode n in nodes) n.id: 100,
    });
    final engine = EngineController(
      app: app,
      store: MemoryEngineStateStore(),
      rulesetBudget: const Duration(milliseconds: 50),
      exitProbeRetryDelays: const <Duration>[Duration(milliseconds: 10)],
      probeSchedulerTick: probeSchedulerTick,
      clock: () => now,
      // Default: per-node path unavailable, so scheduler
      //补测 exercises the whole-group kernel fallback the
      // older tests assert on. Node-level tests inject a
      // recording probe instead.
      nodeUrlProbe: nodeUrlProbe ?? (node, url) async => null,
    );
    if (autoDispose) addTearDown(engine.dispose);
    await Future<void>.delayed(Duration.zero);
    engine.setProfile(engine.profile.copyWith(
      pools: pools,
      finalPoolId: finalPoolId,
      // Every pool is referenced by a rule: an unreferenced
      // shared pool is 未被使用 residue and is not probed.
      policies: <FlowPolicy>[
        for (final ExitPool pool in pools)
          FlowPolicy(
            id: 'rule-${pool.id}',
            name: 'rule-${pool.id}',
            flowClass: FlowClass(
              id: 'c-${pool.id}',
              name: 'c-${pool.id}',
              domainSuffixes: <String>['${pool.id}.example'],
            ),
            poolId: pool.id,
            sharedExit: true,
          ),
      ],
    ));
    expect(await engine.connect(), isTrue);
    engine.debugIngestKernelEvent(
        const KernelStateEvent(KernelState.running, null));
    engine.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
      uplinkBytes: 0,
      downlinkBytes: 0,
      uplinkBps: 0,
      downlinkBps: 0,
    )));
    engine.debugIngestKernelEvent(const KernelGroupsEvent(<KernelGroup>[]));
    return (app, engine);
  }

  /// Two auto pools: pool-a is the exit (final), pool-b is a
  /// non-exit auto pool. Connect probe fires for pool-a only;
  /// stamping pool-a leaves pool-b due (never probed).
  Future<(AppController, EngineController)> twoAutoPools({
    void Function(AppSettings settings)? tweakSettings,
    Duration probeSchedulerTick = const Duration(seconds: 45),
    bool autoDispose = true,
  }) async {
    final (app, engine) = await connectedEngine(
      <ProxyNode>[node('hk1'), node('hk2'), node('jp1'), node('jp2')],
      <ExitPool>[
        ExitPool(id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1', 'hk2']),
        ExitPool(id: 'pool-b', name: 'PoolB', nodeIds: <String>['jp1', 'jp2']),
      ],
      tweakSettings: tweakSettings,
      probeSchedulerTick: probeSchedulerTick,
      autoDispose: autoDispose,
    );
    return (app, engine);
  }

  Future<void> stampExitPool(EngineController engine) async {
    await waitFor(() => urlTestTags.contains('PoolA'), 'connect exit probe');
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }

  /// Connect first sweep covers every due pool (exit via the
  /// kernel group, the rest per-node / group fallback): report
  /// both pools so the round lands and stamps the ledger.
  Future<void> stampConnectSweep(EngineController engine) async {
    await waitFor(() => tagCount('PoolA') == 1 && tagCount('PoolB') == 1,
        'connect first sweep covers exit + non-exit');
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    reportFresh(engine, 'PoolB', <String>['jp1', 'jp2']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }

  test('connect first sweep covers non-exit pool, tick quiet until due',
      () async {
    final (_, engine) = await twoAutoPools();
    // Fresh install shape: no ledger, both pools due. The
    // connect sweep measures the non-exit pool immediately
    // instead of leaving it 未测速 until the first tick.
    await stampConnectSweep(engine);

    // Both pools stamped inside their 15 min interval: no tick
    // dispatch, even after several minutes.
    expect(engine.debugRunProbeSchedulerTick(), isEmpty);
    advance(const Duration(minutes: 10));
    expect(engine.debugRunProbeSchedulerTick(), isEmpty,
        reason: 'not due yet (10m < 15m interval)');
    expect(tagCount('PoolB'), 1);

    // Past the interval both pools are due and merge into one
    // sweep round.
    advance(const Duration(minutes: 6));
    expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-a', 'pool-b'});
    await waitFor(() => tagCount('PoolB') == 2, 'merged due sweep');
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    reportFresh(engine, 'PoolB', <String>['jp1', 'jp2']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  });

  test('tick never probes manual or chain pools', () async {
    final (_, engine) = await connectedEngine(
      <ProxyNode>[node('hk1'), node('hk2'), node('jp1')],
      <ExitPool>[
        ExitPool(id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1', 'hk2']),
        ExitPool(
          id: 'pool-m',
          name: 'PoolM',
          nodeIds: <String>['hk1', 'jp1'],
          selectorType: SelectorType.manual,
          selectedNodeId: 'hk1',
        ),
        ExitPool(
          id: 'pool-c',
          name: 'PoolC',
          nodeIds: <String>['hk1', 'jp1'],
          chainNodeIds: <String>['hk1', 'jp1'],
        ),
      ],
    );
    await stampExitPool(engine);
    advance(const Duration(minutes: 20));
    expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-a'},
        reason: 'only the urltest pool is due-dispatched');
    await waitFor(() => tagCount('PoolA') >= 2, 'exit pool sweep');
    expect(tagCount('PoolM'), 0);
    expect(tagCount('PoolC'), 0);
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  });

  test('coverage-short dispatch is backed off, not re-probed every tick',
      () async {
    final (_, engine) = await twoAutoPools();
    await waitFor(() => tagCount('PoolB') == 1, 'connect sweep dispatch');
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    // No PoolB report lands: it remains due, but the dispatch
    // stamp suppresses re-probing on the next ticks.
    expect(engine.debugRunProbeSchedulerTick(), isEmpty);
    advance(const Duration(minutes: 4));
    expect(engine.debugRunProbeSchedulerTick(), isEmpty,
        reason: 'inside the 5 min dispatch backoff');
    expect(tagCount('PoolB'), 1);

    // Past the backoff the still-due pool dispatches again —
    // coalesced into the in-flight round, so no second trigger
    // for the same group.
    advance(const Duration(minutes: 2));
    expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-b'});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(tagCount('PoolB'), 1, reason: 'coalesced with in-flight round');
    reportFresh(engine, 'PoolB', <String>['jp1', 'jp2']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  });

  test('all-failed round suppresses the tick for one interval', () async {
    final (app, engine) = await twoAutoPools();
    // No healthy member to retire the label: clear the
    // pre-recorded latencies for pool-b members.
    app.state.nodeLatencies.remove('jp1');
    app.state.nodeLatencies.remove('jp2');
    await waitFor(() => tagCount('PoolB') == 1, 'connect sweep dispatch');
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    // Whole PoolB round fails: both members report delay 0.
    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      groupReport('PoolB', <String, (int, int)>{
        'JP1': (0, nowSec),
        'JP2': (0, nowSec),
      }),
    ]));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // Inside the 15 min interval the per-node failure entries
    // suppress re-probing — the tick must not hammer a dead
    // pool. 显示与判定统一：全失败后 nextProbeAt 给下次重试。
    advance(const Duration(minutes: 6));
    expect(engine.debugRunProbeSchedulerTick(), isEmpty,
        reason: 'all-failed round suppresses until its interval');
    expect(tagCount('PoolB'), 1);
    final ExitPool poolB = engine.profile.poolById('pool-b')!;
    expect(engine.poolProbeTiming(poolB).lastAttemptAllFailed, isTrue);
    expect(engine.poolProbeTiming(poolB).nextProbeAt!.isAfter(now), isTrue);

    // Past the interval it probes again (pool-a is due too).
    advance(const Duration(minutes: 10));
    expect(engine.debugRunProbeSchedulerTick(), contains('pool-b'));
    await waitFor(() => tagCount('PoolB') == 2, 'retry after interval');
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    reportFresh(engine, 'PoolB', <String>['jp1', 'jp2']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  });

  test('foreground return补测s all due pools, switch off included', () async {
    final (_, engine) = await twoAutoPools(
      tweakSettings: (AppSettings s) => s.connectProbeEnabled = false,
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(urlTestTags, isEmpty, reason: '连接后自动测速 off: no connect probe');

    engine.setAppForeground(false);
    engine.setAppForeground(true);
    await waitFor(() => tagCount('PoolA') == 1 && tagCount('PoolB') == 1,
        'foreground补测 covers exit + non-exit despite the switch');
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    reportFresh(engine, 'PoolB', <String>['jp1', 'jp2']);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // Stamped: another return inside the interval is quiet.
    engine.setAppForeground(false);
    engine.setAppForeground(true);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(tagCount('PoolA'), 1);
    expect(tagCount('PoolB'), 1);
  });

  test('foreground return with switch on: exit direct + others swept',
      () async {
    final (_, engine) = await twoAutoPools();
    await stampConnectSweep(engine);
    // Make both pools due again.
    advance(const Duration(minutes: 20));
    final int poolABefore = tagCount('PoolA');
    final int poolBBefore = tagCount('PoolB');
    engine.setAppForeground(false);
    engine.setAppForeground(true);
    await waitFor(
        () =>
            tagCount('PoolA') > poolABefore && tagCount('PoolB') > poolBBefore,
        'foreground补测 exit + non-exit');
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    reportFresh(engine, 'PoolB', <String>['jp1', 'jp2']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  });

  test('tick dispatch coalesces with a manual sweep in flight', () async {
    final (_, engine) = await connectedEngine(
      <ProxyNode>[
        node('hk1'),
        node('hk2'),
        node('jp1'),
        node('jp2'),
        node('sg1'),
        node('sg2'),
      ],
      <ExitPool>[
        ExitPool(id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1', 'hk2']),
        ExitPool(id: 'pool-b', name: 'PoolB', nodeIds: <String>['jp1', 'jp2']),
        ExitPool(id: 'pool-c', name: 'PoolC', nodeIds: <String>['sg1', 'sg2']),
      ],
    );
    // Connect first sweep covers all three pools.
    await waitFor(
        () =>
            tagCount('PoolA') == 1 &&
            tagCount('PoolB') == 1 &&
            tagCount('PoolC') == 1,
        'connect sweep covers all pools');
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    reportFresh(engine, 'PoolB', <String>['jp1', 'jp2']);
    reportFresh(engine, 'PoolC', <String>['sg1', 'sg2']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    advance(const Duration(minutes: 20));
    // Separate the manual round's trigger second from the
    // connect reports (same-second stamps count as reported).
    await Future<void>.delayed(const Duration(milliseconds: 1100));

    // Manual sweep of pool-b starts; the tick then finds all
    // pools due and merges: pool-b joins the manual round (no
    // second trigger), the remainder sweeps after it.
    final Future<Map<String, int?>> manual =
        engine.urlTestPools(<String>{'pool-b'});
    await waitFor(() => tagCount('PoolB') == 2, 'manual sweep trigger');
    expect(engine.debugRunProbeSchedulerTick(),
        <String>{'pool-a', 'pool-b', 'pool-c'});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(tagCount('PoolB'), 2, reason: 'no duplicate trigger');
    expect(tagCount('PoolC'), 1, reason: 'remainder waits for manual round');

    reportFresh(engine, 'PoolB', <String>['jp1', 'jp2']);
    await manual;
    await waitFor(() => tagCount('PoolC') == 2, 'remainder sweep');
    expect(tagCount('PoolB'), 2);
    reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
    reportFresh(engine, 'PoolC', <String>['sg1', 'sg2']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  });

  test('scheduler starts on running, stops on disconnect and dispose',
      () async {
    final (_, engine) = await twoAutoPools(
      probeSchedulerTick: const Duration(milliseconds: 30),
    );
    expect(engine.debugProbeSchedulerActive, isTrue,
        reason: 'running session arms the tick');
    await stampConnectSweep(engine);
    // Real ticks fire but dispatch nothing while not due.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(tagCount('PoolB'), 1, reason: 'backoff + stamp keep ticks quiet');

    await engine.disconnect();
    expect(engine.debugProbeSchedulerActive, isFalse,
        reason: 'disconnect cancels the tick');
    expect(engine.debugRunProbeSchedulerTick(), isEmpty,
        reason: 'disconnected tick dispatches nothing');
    advance(const Duration(minutes: 20));
    engine.setAppForeground(false);
    engine.setAppForeground(true);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(tagCount('PoolB'), 1, reason: 'no foreground probe disconnected');
  });

  test('dispose cancels the scheduler tick', () async {
    final (_, engine) = await twoAutoPools(
      probeSchedulerTick: const Duration(milliseconds: 30),
      autoDispose: false,
    );
    expect(engine.debugProbeSchedulerActive, isTrue);
    engine.dispose();
    expect(engine.debugProbeSchedulerActive, isFalse);
  });

  test('home visible + connected tightens traffic notify/sample to 1s',
      () async {
    final (_, engine) = await twoAutoPools(
      tweakSettings: (AppSettings s) => s.trafficRefreshSeconds = 5,
    );
    await stampConnectSweep(engine);

    // Dashboard not reported visible: configured 5 s cadence.
    // (The connect traffic frame already stamped notify.)
    expect(engine.debugTrafficNotifyDue(), isFalse);
    advance(const Duration(seconds: 2));
    expect(engine.debugTrafficNotifyDue(), isFalse,
        reason: 'off-home keeps the 5s setting');
    advance(const Duration(seconds: 3));
    expect(engine.debugTrafficNotifyDue(), isTrue);

    // Home visible: first frame immediate, then 1 s cadence
    // for both notify and sampling.
    engine.setDashboardVisible(true);
    expect(engine.debugTrafficNotifyDue(), isTrue,
        reason: 'showing home refreshes immediately');
    expect(engine.debugTrafficSampleDue(), isTrue);
    advance(const Duration(seconds: 1));
    expect(engine.debugTrafficNotifyDue(), isTrue,
        reason: 'fast lane notify at 1s');
    expect(engine.debugTrafficSampleDue(), isTrue,
        reason: 'fast lane sample at 1s');
    expect(engine.debugTrafficNotifyDue(), isFalse);

    // Leaving home restores the configured cadence.
    engine.setDashboardVisible(false);
    advance(const Duration(seconds: 1));
    expect(engine.debugTrafficNotifyDue(), isFalse,
        reason: 'off-home again: 1s is not enough');
    advance(const Duration(seconds: 4));
    expect(engine.debugTrafficNotifyDue(), isTrue);

    // Background sampling keeps the background cadence (60 s
    // default) even if home was visible.
    engine.setDashboardVisible(true);
    engine.setAppForeground(false);
    advance(const Duration(seconds: 60));
    expect(engine.debugTrafficSampleDue(), isTrue);
    advance(const Duration(seconds: 5));
    expect(engine.debugTrafficSampleDue(), isFalse,
        reason: 'background cadence unchanged by the fast lane');
    engine.setAppForeground(true);
    engine.setDashboardVisible(false);

    // Disconnected: no fast lane.
    await engine.disconnect();
    engine.setDashboardVisible(true);
    expect(engine.debugTrafficNotifyDue(), isTrue);
    advance(const Duration(seconds: 1));
    expect(engine.debugTrafficNotifyDue(), isFalse,
        reason: 'disconnected keeps the 5s setting');
  });

  group('global node+URL ledger referencing', () {
    Future<(AppController, EngineController)> sameMembers({
      String? poolBUrl,
      int poolCount = 2,
    }) async {
      final (app, engine) = await connectedEngine(
        <ProxyNode>[node('hk1'), node('hk2')],
        <ExitPool>[
          for (int i = 0; i < poolCount; i++)
            ExitPool(
              id: 'pool-${String.fromCharCode(97 + i)}',
              name: 'Pool${String.fromCharCode(65 + i)}',
              nodeIds: <String>['hk1', 'hk2'],
              urltestUrl: i == 1 ? poolBUrl : null,
            ),
        ],
      );
      await stampExitPool(engine);
      return (app, engine);
    }

    test('two pools same nodes+URL: one measures, other references', () async {
      final (_, engine) = await sameMembers();
      // Pool-b never triggered, yet ledger coverage from pool-a
      // makes it not due and its timing identical to pool-a.
      expect(tagCount('PoolB'), 0);
      expect(engine.debugRunProbeSchedulerTick(), isEmpty);
      final ExitPool a = engine.profile.poolById('pool-a')!;
      final ExitPool b = engine.profile.poolById('pool-b')!;
      expect(engine.poolProbeTiming(b).lastProbeAt,
          engine.poolProbeTiming(a).lastProbeAt);
      expect(engine.poolProbeTiming(b).nextProbeAt,
          engine.poolProbeTiming(a).nextProbeAt);
      expect(engine.poolProbeTiming(b).nextProbeAt!.isAfter(now), isTrue,
          reason: '没到期不显示已过期');

      // 到期前 1 分钟仍不 due；到期后两池 due 但只触发代表组。
      advance(const Duration(minutes: 14));
      expect(engine.poolProbeTiming(b).nextProbeAt!.isAfter(now), isTrue);
      expect(engine.debugRunProbeSchedulerTick(), isEmpty);
      // Past the 15-minute interval (the stamp's real time is a
      // little after the fake clock's start, so overshoot).
      advance(const Duration(minutes: 2));
      final int triggersBefore = urlTestTags.length;
      expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-a', 'pool-b'});
      await waitFor(() => urlTestTags.length == triggersBefore + 1,
          'one representative trigger for both pools');
      reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
      reportFresh(engine, 'PoolB', <String>['hk1', 'hk2']);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });

    test('manual sweep forces re-probe despite fresh ledger', () async {
      final (_, engine) = await sameMembers();
      expect(engine.debugRunProbeSchedulerTick(), isEmpty);
      final Future<Map<String, int?>> manual =
          engine.urlTestPools(<String>{'pool-b'});
      await waitFor(() => tagCount('PoolB') == 1, 'manual 测速无视账本新鲜度真测');
      reportFresh(engine, 'PoolB', <String>['hk1', 'hk2']);
      await manual;
      // 手动测后共享池 timing 同步刷新、next 在未来。
      final ExitPool a = engine.profile.poolById('pool-a')!;
      final ExitPool b = engine.profile.poolById('pool-b')!;
      expect(engine.poolProbeTiming(a).lastProbeAt,
          engine.poolProbeTiming(b).lastProbeAt);
      expect(engine.poolProbeTiming(a).nextProbeAt!.isAfter(now), isTrue);
      expect(engine.debugRunProbeSchedulerTick(), isEmpty);
    });

    test('five pools same members: one round, manual all one trigger',
        () async {
      final (_, engine) = await sameMembers(poolCount: 5);
      expect(engine.debugRunProbeSchedulerTick(), isEmpty,
          reason: '五池同批节点引用同一账本');
      advance(const Duration(minutes: 16));
      final int before = urlTestTags.length;
      expect(engine.debugRunProbeSchedulerTick(), hasLength(5));
      await waitFor(() => urlTestTags.length == before + 1,
          'five pools, one representative trigger');
      for (final String tag in <String>[
        'PoolA',
        'PoolB',
        'PoolC',
        'PoolD',
        'PoolE'
      ]) {
        reportFresh(engine, tag, <String>['hk1', 'hk2']);
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final int manualBefore = urlTestTags.length;
      final Future<Map<String, int?>> manual = engine.urlTestAll();
      await waitFor(() => urlTestTags.length == manualBefore + 1,
          'manual all still de-duplicates identical member sets');
      for (final String tag in <String>[
        'PoolA',
        'PoolB',
        'PoolC',
        'PoolD',
        'PoolE'
      ]) {
        reportFresh(engine, tag, <String>['hk1', 'hk2']);
      }
      await manual;
    });

    test('different per-pool URL does not reference the other pool', () async {
      final (_, engine) =
          await sameMembers(poolBUrl: 'https://other.example.com/204');
      // Connect sweep already measured pool-b at its own URL
      // (the kernel-covered exclusion is per node+URL), so it
      // is stamped and not due.
      await waitFor(() => tagCount('PoolB') == 1, 'pool-b own probe');
      reportFresh(engine, 'PoolB', <String>['hk1', 'hk2']);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(engine.debugRunProbeSchedulerTick(), isEmpty, reason: '网址不同各自落账');
    });

    test('changing global probe URL invalidates referenced results', () async {
      final (app, engine) = await sameMembers();
      expect(engine.debugRunProbeSchedulerTick(), isEmpty);
      app.settings.probeUrl = 'https://changed.example.com/generate_204';
      final ExitPool b = engine.profile.poolById('pool-b')!;
      expect(engine.poolProbeTiming(b).lastProbeAt, isNull,
          reason: '改网址后旧结果不引用');
      expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-a', 'pool-b'});
      await waitFor(() => urlTestTags.length >= 2, 're-probe at new URL');
      reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
      reportFresh(engine, 'PoolB', <String>['hk1', 'hk2']);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(engine.debugRunProbeSchedulerTick(), isEmpty, reason: '新网址测完重新引用');
    });

    test('changing interval setting moves due judgement and timing', () async {
      final (app, engine) = await sameMembers();
      advance(const Duration(minutes: 10));
      expect(engine.debugRunProbeSchedulerTick(), isEmpty, reason: '15m 间隔未到期');
      app.settings.urltestIntervalMinutes = 5;
      final ExitPool b = engine.profile.poolById('pool-b')!;
      expect(engine.poolProbeTiming(b).interval, const Duration(minutes: 5));
      expect(engine.poolProbeTiming(b).nextProbeAt!.isAfter(now), isFalse,
          reason: '改短间隔后 timing 随之到期');
      app.settings.urltestIntervalMinutes = 60;
      expect(engine.poolProbeTiming(b).nextProbeAt!.isAfter(now), isTrue,
          reason: '改长间隔后恢复未到期');
      expect(engine.debugRunProbeSchedulerTick(), isEmpty);
      app.settings.urltestIntervalMinutes = 5;
      expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-a', 'pool-b'});
      await waitFor(() => urlTestTags.length >= 2, 'due at new interval');
      reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
      reportFresh(engine, 'PoolB', <String>['hk1', 'hk2']);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });

    test('node config change invalidates referenced results', () async {
      final (_, engine) = await sameMembers();
      expect(engine.debugRunProbeSchedulerTick(), isEmpty);
      ProxyNode changed(String id) => ProxyNode(
            id: id,
            name: id.toUpperCase(),
            protocol: ProxyProtocol.vless,
            server: '$id-new.example.com',
            port: 443,
            uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
            options: const <String, dynamic>{'tls': true},
          );
      engine.setNodes(<ProxyNode>[changed('hk1'), changed('hk2')]);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-a', 'pool-b'},
          reason: '节点配置变更后旧账本不引用');
      await waitFor(() => urlTestTags.length >= 2, 're-probe changed nodes');
      reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
      reportFresh(engine, 'PoolB', <String>['hk1', 'hk2']);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });

    test('failure results expire on the interval, not cited forever', () async {
      final (_, engine) = await sameMembers();
      final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        groupReport('PoolA', <String, (int, int)>{
          'HK1': (0, nowSec + 2),
          'HK2': (0, nowSec + 2),
        }),
      ]));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(engine.debugRunProbeSchedulerTick(), isEmpty,
          reason: '失败结果在有效期内抑制补测');
      advance(const Duration(minutes: 16));
      expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-a', 'pool-b'},
          reason: '失败过期后重新补测');
      await waitFor(() => urlTestTags.length >= 2, 'retry after failure');
      reportFresh(engine, 'PoolA', <String>['hk1', 'hk2']);
      reportFresh(engine, 'PoolB', <String>['hk1', 'hk2']);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
  });
  group('node-level expiry补测', () {
    test('compiler emits per-node probe user pinned to the node', () {
      final RoutingProfile profile = RoutingProfile(
        id: 'p',
        name: 'p',
        pools: <ExitPool>[
          ExitPool(id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1']),
          ExitPool(
            id: 'pool-m',
            name: 'PoolM',
            nodeIds: <String>['hk2'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'hk2',
          ),
        ],
        finalPoolId: 'pool-a',
      );
      final Map<String, dynamic> config =
          compileConfig(profile, <ProxyNode>[node('hk1'), node('hk2')]);
      final List<Map<String, dynamic>> rules =
          ((config['route'] as Map)['rules'] as List)
              .cast<Map<String, dynamic>>();
      final Map<String, dynamic> nodeRule = rules.firstWhere(
        (Map<String, dynamic> r) =>
            (r['auth_user'] as List?)?.contains('probe-node-hk1') ?? false,
      );
      expect(nodeRule['outbound'], 'HK1');
      expect(
        rules.any((Map<String, dynamic> r) =>
            (r['auth_user'] as List?)?.contains('probe-node-hk2') ?? false),
        isFalse,
        reason: 'manual pool members get no node probe user',
      );
    });

    test('partial expiry probes only the expired node', () async {
      final List<String> probed = <String>[];
      final (_, engine) = await connectedEngine(
        <ProxyNode>[node('hk1'), node('hk2')],
        <ExitPool>[
          ExitPool(
              id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1', 'hk2']),
        ],
        nodeUrlProbe: (ProxyNode n, String url) async {
          probed.add(n.id);
          return const ProbeResult(latencyMs: 80);
        },
      );
      await waitFor(() => urlTestTags.contains('PoolA'), 'connect exit probe');
      final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      // hk1 fresh, hk2 measured 20 minutes ago: only hk2 expired.
      engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        groupReport('PoolA', <String, (int, int)>{
          'HK1': (90, nowSec),
          'HK2': (90, nowSec - 20 * 60),
        }),
      ]));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-a'});
      await waitFor(() => probed.isNotEmpty, 'expired node probe');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(probed, <String>['hk2'], reason: '只补测过期节点，不整池重测');
      expect(tagCount('PoolA'), 1, reason: 'no whole-group trigger');
      // Ledger refreshed: pool no longer due, timing in future.
      expect(engine.debugRunProbeSchedulerTick(), isEmpty);
      final ExitPool a = engine.profile.poolById('pool-a')!;
      expect(engine.poolProbeTiming(a).nextProbeAt!.isAfter(now), isTrue);
    });

    test('short-interval pool triggers, long-interval pool references',
        () async {
      final List<String> probed = <String>[];
      final (_, engine) = await connectedEngine(
        <ProxyNode>[node('hk1'), node('hk2')],
        <ExitPool>[
          ExitPool(
              id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1', 'hk2']),
          ExitPool(
            id: 'pool-b',
            name: 'PoolB',
            nodeIds: <String>['hk1', 'hk2'],
            selectorType: SelectorType.smart,
          ),
        ],
        tweakSettings: (AppSettings s) => s.smartUrltestIntervalSeconds = 60,
        nodeUrlProbe: (ProxyNode n, String url) async {
          probed.add(n.id);
          return const ProbeResult(latencyMs: 80);
        },
      );
      await stampExitPool(engine);
      // 2 minutes: smart pool-b (60s) expired, auto pool-a
      // (15m) still fresh — only pool-b dispatches, probing
      // the shared nodes once.
      advance(const Duration(minutes: 2));
      expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-b'});
      await waitFor(() => probed.length == 2, 'short pool node probes');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(probed.toSet(), <String>{'hk1', 'hk2'});
      // Long pool references the refreshed ledger: not due,
      // next probe in the future, no re-probe.
      expect(engine.debugRunProbeSchedulerTick(), isEmpty);
      final ExitPool a = engine.profile.poolById('pool-a')!;
      expect(engine.poolProbeTiming(a).nextProbeAt!.isAfter(now), isTrue,
          reason: '长间隔池引用短池补测结果，未到期不显示过期');
      advance(const Duration(minutes: 2));
      expect(engine.debugRunProbeSchedulerTick(), <String>{'pool-b'},
          reason: '短池再次到期，长池仍引用');
    });
  });
}
