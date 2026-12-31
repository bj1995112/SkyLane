/// Engine state-machine batch: node/detour fingerprint sync,
/// reload receipts, crash self-heal budget, serialised lifecycle,
/// config preflight, ruleset cache sanitation, data-plane health
/// probe, probe anti-pollution and persist splitting.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/daily_traffic.dart';
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'temp_dir_cleanup.dart';

ProxyNode node(String id, {int port = 443}) => ProxyNode(
      id: id,
      name: id.toUpperCase(),
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: port,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: const <String, dynamic>{'tls': true},
    );

class CountingStore extends MemoryEngineStateStore {
  int saves = 0;
  @override
  Future<void> save(Map<String, dynamic> state) async {
    saves++;
    await super.save(state);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.skylane.app/kernel');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  var startCalls = 0;
  var stopCalls = 0;
  var urlTestCalls = 0;
  Future<bool> Function()? prepareImpl;
  Future<bool> Function()? startImpl;

  setUp(() {
    startCalls = 0;
    stopCalls = 0;
    urlTestCalls = 0;
    prepareImpl = null;
    startImpl = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'prepareVpn' => await (prepareImpl?.call() ?? Future<bool>.value(true)),
        'start' => await () async {
            startCalls++;
            return startImpl?.call() ?? true;
          }(),
        'stop' => () {
            stopCalls++;
            return true;
          }(),
        'urlTestGroup' => () {
            urlTestCalls++;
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

  EngineController engine({
    AppController? app,
    EngineStateStore? store,
    Duration reloadAckTimeout = const Duration(seconds: 20),
    List<Duration> selfHealBackoff = const <Duration>[Duration(seconds: 5)],
    Duration selfHealStablePeriod = const Duration(minutes: 5),
    Duration healthProbeInterval = const Duration(seconds: 30),
    int healthFailureThreshold = 3,
    ConfigPreflight? configPreflight,
    DataPlaneProbe? dataPlaneProbe,
    DateTime Function()? clock,
    NodeUrlProbe? nodeUrlProbe,
  }) {
    final e = EngineController(
      app: app,
      store: store ?? MemoryEngineStateStore(),
      rulesetBudget: const Duration(milliseconds: 50),
      reloadAckTimeout: reloadAckTimeout,
      selfHealBackoff: selfHealBackoff,
      selfHealStablePeriod: selfHealStablePeriod,
      healthProbeInterval: healthProbeInterval,
      healthFailureThreshold: healthFailureThreshold,
      configPreflight: configPreflight,
      dataPlaneProbe: dataPlaneProbe,
      clock: clock,
      // Default: per-node补测 unavailable (whole-group
      // fallback), never a real HttpClient in tests.
      nodeUrlProbe: nodeUrlProbe ?? (node, url) async => null,
    );
    addTearDown(e.dispose);
    return e;
  }

  Future<void> waitFor(bool Function() condition, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('timed out waiting for $what');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<void> connectRunning(EngineController e) async {
    expect(await e.connect(), isTrue);
    e.debugIngestKernelEvent(const KernelStateEvent(KernelState.running, null));
    expect(e.connected, isTrue);
  }

  group('settings fingerprint guard', () {
    test('every CompileOptions field is fingerprinted', () {
      final compiler = File('lib/core/compiler.dart').readAsStringSync();
      final classStart = compiler.indexOf('class CompileOptions');
      final classEnd = compiler.indexOf('\n}\n', classStart);
      final body = compiler.substring(classStart, classEnd);
      final fields = RegExp(r'^\s+final [\w<>?]+ (\w+);', multiLine: true)
          .allMatches(body)
          .map((m) => m.group(1)!)
          .toSet();
      expect(fields.length, greaterThan(30));
      final engineSource =
          File('lib/app/engine_controller.dart').readAsStringSync();
      final fpStart = engineSource.indexOf('_computeSettingsFingerprint()');
      final fpEnd = engineSource.indexOf('_nodesFingerprint', fpStart);
      final fingerprintBody = engineSource.substring(fpStart, fpEnd);
      for (final field in fields) {
        expect(fingerprintBody, contains('o.$field'),
            reason: 'CompileOptions.$field missing from settings fingerprint');
      }
    });
  });

  group('config preflight', () {
    test('validator catches dup tags, dangling detour, cycle, port clash', () {
      final problems = EngineController.validateCompiledConfig(
        <String, dynamic>{
          'outbounds': <Map<String, dynamic>>[
            <String, dynamic>{'tag': 'a', 'detour': 'b'},
            <String, dynamic>{'tag': 'b', 'detour': 'a'},
            <String, dynamic>{'tag': 'a'},
            <String, dynamic>{'tag': 'c', 'detour': 'ghost'},
          ],
          'route': <String, dynamic>{'final': 'nowhere'},
          'inbounds': <Map<String, dynamic>>[
            <String, dynamic>{'tag': 'in1', 'listen_port': 7890},
            <String, dynamic>{'tag': 'in2', 'listen_port': 7890},
          ],
          'dns': <String, dynamic>{
            'servers': <Map<String, dynamic>>[
              <String, dynamic>{'tag': 'dns-remote'},
            ],
            'final': 'dns-ghost',
          },
        },
      );
      expect(problems.join(), contains('重复'));
      expect(problems.join(), contains('环'));
      expect(problems.join(), contains('ghost'));
      expect(problems.join(), contains('端口冲突'));
      expect(problems.join(), contains('dns.final'));
    });

    test('preflight failure on reload never touches running kernel', () async {
      var block = false;
      final e = engine(
        configPreflight: (_) => block ? <String>['注入的预检失败'] : const <String>[],
      );
      e.setNodes(<ProxyNode>[node('hk1')]);
      await connectRunning(e);
      expect(startCalls, 1);
      block = true;
      e.setNodes(<ProxyNode>[node('hk1', port: 8443)]);
      await waitFor(
          () => e.lastReloadReceipt.state == ReloadReceiptState.preflightFailed,
          'preflight failure receipt');
      expect(startCalls, 1, reason: 'bad config must not reach kernel');
      expect(e.connected, isTrue);
      expect(e.lastReloadReceipt.state, ReloadReceiptState.preflightFailed);
      expect(e.lastError, contains('预检未通过'));
    });
  });

  group('node sync + reload receipt', () {
    test('node change hot-reloads; accepted -> applied via marker', () async {
      final e = engine();
      e.setNodes(<ProxyNode>[node('hk1')]);
      await connectRunning(e);
      e.setNodes(<ProxyNode>[node('hk1', port: 8443)]);
      // Reload is async (sanitize + compile + hand-off); a fixed
      // delay flakes under parallel test load, so wait for the
      // observable outcome instead.
      await waitFor(() => startCalls == 2, 'reload dispatched');
      await waitFor(
          () => e.lastReloadReceipt.state == ReloadReceiptState.accepted,
          'reload accepted');
      e.debugIngestKernelEvent(const KernelLogEvent('info', '[core] 配置已应用', 0));
      expect(e.lastReloadReceipt.state, ReloadReceiptState.applied);
    });

    test('rolled-back marker and ack timeout are distinct receipts', () async {
      final e = engine(reloadAckTimeout: const Duration(milliseconds: 500));
      e.setNodes(<ProxyNode>[node('hk1')]);
      await connectRunning(e);
      e.setNodes(<ProxyNode>[node('hk1', port: 8443)]);
      await waitFor(
          () => e.lastReloadReceipt.state == ReloadReceiptState.accepted,
          'reload accepted');
      e.debugIngestKernelEvent(const KernelLogEvent('error', '配置已回滚到上一配置', 0));
      expect(e.lastReloadReceipt.state, ReloadReceiptState.rolledBack);
      // Next reload gets no marker: ack timeout, not fake success.
      e.setNodes(<ProxyNode>[node('hk1', port: 9443)]);
      await waitFor(
          () => e.lastReloadReceipt.state == ReloadReceiptState.timedOut,
          'ack timeout receipt');
    });

    test('preset switch while connected: requested -> accepted -> applied',
        () async {
      final e = engine();
      e.setNodes(<ProxyNode>[node('hk1')]);
      await connectRunning(e);
      expect(e.selectPreset('preset-minimal'), isTrue);
      // The banner keys off this receipt: it must be pending
      // immediately, not only once the kernel accepts.
      expect(e.lastReloadReceipt.state, ReloadReceiptState.requested);
      await waitFor(
          () => e.lastReloadReceipt.state == ReloadReceiptState.accepted,
          'reload accepted');
      e.debugIngestKernelEvent(
          const KernelLogEvent('info', '[reload] 配置已应用', 0));
      expect(e.lastReloadReceipt.state, ReloadReceiptState.applied);
    });

    test('applied marker beating the start reply is not overwritten', () async {
      final e = engine();
      e.setNodes(<ProxyNode>[node('hk1')]);
      await connectRunning(e);
      final reply = Completer<bool>();
      startImpl = () => reply.future;
      e.setNodes(<ProxyNode>[node('hk1', port: 8443)]);
      await waitFor(() => startCalls == 2, 'reload dispatched');
      // Native marker lands before the method-channel reply.
      e.debugIngestKernelEvent(
          const KernelLogEvent('info', '[reload] 配置已应用', 0));
      expect(e.lastReloadReceipt.state, ReloadReceiptState.applied);
      reply.complete(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(e.lastReloadReceipt.state, ReloadReceiptState.applied,
          reason: 'late accepted must not resurrect a pending receipt');
    });

    test('edit during reload starting flushes on the duplicate running',
        () async {
      final e = engine();
      e.setNodes(<ProxyNode>[node('hk1')]);
      await connectRunning(e);
      e.setNodes(<ProxyNode>[node('hk1', port: 8443)]);
      await waitFor(
          () => e.lastReloadReceipt.state == ReloadReceiptState.accepted,
          'first reload accepted');
      // Native reload flips the kernel to starting; an edit in
      // that window queues behind it. The following running
      // event is a "duplicate" for the connect generation and
      // used to return early, dropping the queued edit forever.
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.starting, null));
      e.setNodes(<ProxyNode>[node('hk1', port: 9443)]);
      expect(e.pendingReloadAfterStart, isTrue);
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      await waitFor(() => startCalls == 3, 'queued edit flushed');
      expect(e.pendingReloadAfterStart, isFalse);
      await waitFor(
          () => e.lastReloadReceipt.state == ReloadReceiptState.accepted,
          'flushed reload accepted');
    });

    test('edits during start queue and flush once on running', () async {
      final e = engine();
      e.setNodes(<ProxyNode>[node('hk1')]);
      expect(await e.connect(), isTrue);
      expect(e.kernelState, KernelState.starting);
      e.setNodes(<ProxyNode>[node('hk1', port: 8443)]);
      e.setNodes(<ProxyNode>[node('hk1', port: 9443)]);
      expect(e.pendingReloadAfterStart, isTrue);
      expect(startCalls, 1);
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      await waitFor(() => startCalls == 2, 'one coalesced flush reload');
      expect(e.pendingReloadAfterStart, isFalse);
    });

    test('detour change via app controller hot-reloads', () async {
      final dir = await Directory.systemTemp.createTemp('skylane-detour');
      addTearDown(() => dir.deleteTemp());
      final app = AppController(store: AppStore(directory: dir));
      addTearDown(app.dispose);
      app.state.manualNodes.addAll(<ProxyNode>[node('hk1'), node('jp1')]);
      final e = engine(app: app);
      await connectRunning(e);
      final before = startCalls;
      app.setNodeDetour('hk1', 'jp1');
      // Reload dispatch is async (sanitize/compile first); a
      // fixed 50ms wait flakes under CI load, poll instead.
      await waitFor(() => startCalls == before + 1, 'detour reload dispatched');
    });
  });

  group('crash self-heal', () {
    test('crash consumes budget, restart recovers, stable refills', () async {
      final e = engine(
        selfHealBackoff: const <Duration>[
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
        ],
        selfHealStablePeriod: const Duration(milliseconds: 80),
      );
      e.setNodes(<ProxyNode>[node('hk1')]);
      await connectRunning(e);
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.error, 'core crashed'));
      expect(e.selfHealState, SelfHealState.scheduled);
      expect(e.selfHealAttempts, 1);
      await waitFor(() => startCalls == 2, 'heal restart');
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(e.selfHealAttempts, 0, reason: 'stable period refilled budget');
    });

    test('budget exhaustion stops retrying and notifies', () async {
      final e = engine(
        selfHealBackoff: const <Duration>[Duration(milliseconds: 20)],
        selfHealStablePeriod: const Duration(seconds: 30),
      );
      e.setNodes(<ProxyNode>[node('hk1')]);
      await connectRunning(e);
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.error, 'crash 1'));
      await waitFor(() => startCalls == 2, 'heal restart');
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      // Crash again before the stable period: budget already spent.
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.error, 'crash 2'));
      expect(e.selfHealState, SelfHealState.exhausted);
      expect(e.notifications.any((l) => l.message.contains('自愈')), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(startCalls, 2, reason: 'no further automatic restarts');
      // Manual connect refills.
      expect(await e.connect(), isTrue);
      expect(e.selfHealAttempts, 0);
    });

    test('user disconnect cancels a scheduled heal', () async {
      final e = engine(
        selfHealBackoff: const <Duration>[Duration(milliseconds: 40)],
      );
      e.setNodes(<ProxyNode>[node('hk1')]);
      await connectRunning(e);
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.error, 'crash'));
      expect(e.selfHealState, SelfHealState.scheduled);
      await e.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(startCalls, 1, reason: 'stale heal must not hijack');
    });
  });

  group('serialised lifecycle', () {
    test('disconnect during VPN dialog leaves no orphan start', () async {
      prepareImpl = () =>
          Future<bool>.delayed(const Duration(milliseconds: 80), () => true);
      final e = engine();
      e.setNodes(<ProxyNode>[node('hk1')]);
      final Future<bool> connecting = e.connect();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final Future<void> disconnecting = e.disconnect();
      expect(await connecting, isFalse);
      await disconnecting;
      expect(startCalls, 0);
      expect(stopCalls, greaterThanOrEqualTo(1));
      expect(e.kernelState, KernelState.stopped);
    });
  });

  group('data-plane health', () {
    test('consecutive failures degrade, switch, then heal-restart', () async {
      final e = engine(
        healthProbeInterval: const Duration(milliseconds: 25),
        healthFailureThreshold: 2,
        selfHealBackoff: const <Duration>[Duration(milliseconds: 20)],
        dataPlaneProbe: (_) async => false,
      );
      e.setNodes(<ProxyNode>[node('hk1')]);
      await connectRunning(e);
      await waitFor(() => urlTestCalls >= 1, 'switch attempt urltest');
      expect(e.dataPlaneDegraded || e.healthConsecutiveFailures > 0, isTrue);
      await waitFor(() => startCalls >= 2, 'heal restart after health failure');
    });

    test('probeMixedPort speaks SOCKS greeting', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((socket) {
        socket.listen((data) {
          if (data.length >= 3 && data[0] == 0x05) {
            socket.add(const <int>[0x05, 0x00]);
          }
        });
      });
      expect(await probeMixedPort(server.port), isTrue);
      expect(await probeMixedPort(1, timeout: const Duration(seconds: 1)),
          isFalse);
    });
  });

  group('ruleset cache sanitation', () {
    test('corrupt cached path cleared before connect compile', () async {
      final dir = await Directory.systemTemp.createTemp('skylane-corrupt');
      addTearDown(() => dir.deleteTemp());
      final corrupt = File('${dir.path}/bad.srs');
      await corrupt.writeAsString('not an srs file at all');
      final e = engine();
      e.setNodes(<ProxyNode>[node('hk1')]);
      e.setProfile(e.profile.copyWith(ruleSets: <RuleSetRef>[
        RuleSetRef(
          tag: 'bad-set',
          url: 'https://example.com/bad.srs',
          path: corrupt.path,
        ),
      ]));
      await connectRunning(e);
      expect(e.profile.ruleSets.single.path, isNull);
      expect(e.logs.any((l) => l.message.contains('缓存已损坏')), isTrue);
    });
  });

  group('probe anti-pollution', () {
    test('probeNodes dedupes same-id copies', () async {
      ProxyNode udp(String id) => ProxyNode(
            id: id,
            name: id,
            protocol: ProxyProtocol.hysteria2,
            server: 'x.example.com',
            port: 443,
          );
      var lastTotal = 0;
      final results = await probeNodes(
        <ProxyNode>[udp('a'), udp('a'), udp('b')],
        onProgress: (_, total) => lastTotal = total,
      );
      expect(results, hasLength(2));
      expect(lastTotal, 2);
    });

    test('timeout does not overwrite fresh good latency; refused does',
        () async {
      final dir = await Directory.systemTemp.createTemp('skylane-latency');
      addTearDown(() => dir.deleteTemp());
      final app = AppController(store: AppStore(directory: dir));
      addTearDown(app.dispose);
      app.state.manualNodes.add(node('hk1'));
      app.recordLatencies(<String, int?>{'hk1': 120});
      app.recordLatencyOutcomes(
        <String, ({int? ms, String? error})>{
          'hk1': (ms: null, error: '经代理测速超时'),
        },
        source: 'urltest',
      );
      expect(app.latencyOf('hk1')?.latencyMs, 120);
      expect(app.latencyOf('hk1')?.history.length, 2);
      app.recordLatencyOutcomes(
        <String, ({int? ms, String? error})>{
          'hk1': (ms: null, error: '经代理未连通'),
        },
        source: 'urltest',
      );
      expect(app.latencyOf('hk1')?.latencyMs, isNull);
    });
  });

  group('exit probe triggers', () {
    test(
        'selection change, reload running and foreground return '
        'do not re-probe before the pool interval is due', () async {
      final dir = await Directory.systemTemp.createTemp('skylane-probe-loop');
      addTearDown(() => dir.deleteTemp());
      final app = AppController(store: AppStore(directory: dir));
      addTearDown(app.dispose);
      app.state.manualNodes.addAll(<ProxyNode>[node('hk1'), node('jp1')]);
      var now = DateTime(2026, 12, 29, 21, 30);
      final List<String> probed = <String>[];
      final e = engine(
        app: app,
        clock: () => now,
        nodeUrlProbe: (ProxyNode n, String url) async {
          probed.add(n.id);
          return const ProbeResult(latencyMs: 80);
        },
      );
      await Future<void>.delayed(Duration.zero);
      await connectRunning(e);
      // onOpen waits for the first status/groups frames.
      e.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
        uplinkBytes: 0,
        downlinkBytes: 0,
        uplinkBps: 0,
        downlinkBps: 0,
      )));
      e.debugIngestKernelEvent(const KernelGroupsEvent(<KernelGroup>[]));
      await waitFor(() => urlTestCalls >= 1, 'connect exit probe');
      expect(urlTestCalls, 1);

      // Kernel re-picks the exit: the group report alone must not
      // trigger another sweep (that was the flap loop). The
      // full-coverage report stamps the ledger at `now`.
      final int nowSec = now.millisecondsSinceEpoch ~/ 1000;
      e.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        KernelGroup(
          tag: 'Proxy',
          type: 'urltest',
          selected: 'JP1',
          items: <KernelGroupItem>[
            KernelGroupItem(
              tag: 'HK1',
              type: 'vless',
              urlTestDelayMs: 100,
              urlTestTimeSec: nowSec,
            ),
            KernelGroupItem(
              tag: 'JP1',
              type: 'vless',
              urlTestDelayMs: 90,
              urlTestTimeSec: nowSec,
            ),
          ],
        ),
      ]));
      // Hot-reload cycle: starting -> running, same generation.
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.starting, null));
      e.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      // Foreground return before the balanced 15-minute urltest
      // interval is due: 打开时 is a due-check, not a force.
      e.setAppForeground(false);
      e.setAppForeground(true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(urlTestCalls, 1);
      expect(probed, isEmpty, reason: 'not due: no node补测 either');
      now = now.add(const Duration(minutes: 6));
      e.setAppForeground(false);
      e.setAppForeground(true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(urlTestCalls, 1,
          reason: '6m < 15m interval: still not due, no old 5m cooldown');
      expect(probed, isEmpty);

      // Once the pool interval has elapsed, a foreground return
      //补测s the expired members node by node — each exactly
      // once, with no whole-group urlTestGroup re-trigger.
      now = now.add(const Duration(minutes: 10));
      e.setAppForeground(false);
      e.setAppForeground(true);
      await waitFor(() => probed.length >= 2, 'foreground补测 when due');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(probed.toSet(), <String>{'hk1', 'jp1'});
      expect(urlTestCalls, 1, reason: 'node-level补测, no group trigger');
      //补测 stamped the ledger at the advanced clock: another
      // return inside the interval stays quiet.
      e.setAppForeground(false);
      e.setAppForeground(true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(probed.length, 2);
      expect(urlTestCalls, 1);
    });
  });

  group('persist splitting + revisions', () {
    test('traffic accounting does not rewrite profile/app state', () async {
      final dir = await Directory.systemTemp.createTemp('skylane-persist');
      addTearDown(() => dir.deleteTemp());
      final app = AppController(store: AppStore(directory: dir));
      addTearDown(app.dispose);
      app.state.manualNodes.add(node('hk1'));
      final store = CountingStore();
      final e = engine(app: app, store: store);
      await Future<void>.delayed(Duration.zero);
      final int profileRevision = app.profileRevision;
      final int stateRevision = app.stateRevision;
      final int saves = store.saves;
      e.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
        uplinkBytes: 0,
        downlinkBytes: 0,
        uplinkBps: 0,
        downlinkBps: 0,
      )));
      e.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
        uplinkBytes: 1000,
        downlinkBytes: 2000,
        uplinkBps: 0,
        downlinkBps: 0,
      )));
      await Future<void>.delayed(Duration.zero);
      expect(store.saves, greaterThan(saves),
          reason: 'engine bookkeeping persisted');
      expect(app.profileRevision, profileRevision);
      expect(app.stateRevision, stateRevision,
          reason: 'accounting must not persist whole app state');
      expect(e.todayTraffic.totalBytes, 3000);
    });

    test('profileRevision bumps only on profile replacement', () async {
      final dir = await Directory.systemTemp.createTemp('skylane-revision');
      addTearDown(() => dir.deleteTemp());
      final app = AppController(store: AppStore(directory: dir));
      addTearDown(app.dispose);
      final int p0 = app.profileRevision;
      app.recordLatencies(<String, int?>{'x': 10});
      expect(app.profileRevision, p0);
      app.setActiveProfile(RoutingProfile(id: 'p1', name: 'P1'));
      expect(app.profileRevision, p0 + 1);
    });

    test('DailyTraffic.add bumps revision, ignores negatives', () {
      final bucket = DailyTraffic(day: '2026-12-29');
      bucket.add(uplink: 10, downlink: 20);
      bucket.add(uplink: -5);
      expect(bucket.totalBytes, 30);
      expect(bucket.revision, 1);
    });
  });
}
