/// Kernel-not-ready defense batch: a urlTestGroup RPC that
/// refuses (command client not subscribed yet, e.g. right after
/// a reconnect) must not stamp the probe ledger or record
/// members as 经代理测速超时； benign [stage] diagnostics aggregate
/// and restore downgraded instead of flooding / leaving stale
/// warnings; insights copy distinguishes 未上报 from a true zero.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/insights_page.dart';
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
  FutureOr<bool> Function(String groupTag) urlTestImpl = (_) => true;

  setUp(() {
    urlTestCalls = 0;
    urlTestImpl = (_) => true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'prepareVpn' => true,
        'start' => true,
        'stop' => true,
        'urlTestGroup' => () async {
            urlTestCalls++;
            final args = call.arguments as Map<dynamic, dynamic>?;
            return urlTestImpl('${args?['groupTag']}');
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

  /// First status + groups frames of the session: the onOpen
  /// probe waits for both before issuing its RPC.
  void sendFirstFrames(EngineController engine) {
    engine.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
      uplinkBytes: 0,
      downlinkBytes: 0,
      uplinkBps: 0,
      downlinkBps: 0,
    )));
    engine.debugIngestKernelEvent(const KernelGroupsEvent(<KernelGroup>[]));
  }

  group('urlTest trigger refused (kernel not ready)', () {
    test(
        'false trigger: no ledger stamp, no timeout latency, '
        'info log; next due probe still fires', () async {
      final dir = await Directory.systemTemp.createTemp('skylane-notready');
      addTearDown(() => dir.deleteTemp());
      final app = AppController(store: AppStore(directory: dir));
      addTearDown(app.dispose);
      app.state.manualNodes.addAll(<ProxyNode>[node('hk1'), node('jp1')]);
      app.recordLatencies(<String, int?>{'hk1': 120, 'jp1': 130});
      final int hkHistory = app.latencyOf('hk1')!.history.length;

      urlTestImpl = (_) => false;
      final engine = EngineController(
        app: app,
        store: MemoryEngineStateStore(),
        rulesetBudget: const Duration(milliseconds: 50),
        exitProbeRetryDelays: const <Duration>[
          Duration(milliseconds: 10),
          Duration(milliseconds: 10),
        ],
      );
      addTearDown(engine.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(await engine.connect(), isTrue);
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      // onOpen waits for the first status/groups frames: no RPC
      // races the command-client subscription any more.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(urlTestCalls, 0, reason: 'probe waits for first frames');
      sendFirstFrames(engine);
      // Refused RPC retries with backoff (1 + 2 retries), then
      // leaves the generation unmarked.
      await waitFor(() => urlTestCalls >= 3, 'connect exit probe retries');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(urlTestCalls, 3);
      // Unmarked generation: the next running event tries again
      // instead of the onOpen chance being consumed.
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      await waitFor(() => urlTestCalls >= 6, 'unmarked generation retries');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(urlTestCalls, 6);

      // Manual sweep: every trigger refuses, so the round is
      // abandoned fast (not after the full timeout), returns
      // empty, and writes no 经代理测速超时 over real latencies.
      final Stopwatch sw = Stopwatch()..start();
      final Map<String, int?> result =
          await engine.urlTestAll(timeout: const Duration(seconds: 5));
      sw.stop();
      expect(result, isEmpty);
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      expect(app.latencyOf('hk1')?.latencyMs, 120);
      expect(app.latencyOf('hk1')?.history.length, hkHistory);
      expect(app.latencyOf('jp1')?.latencyMs, 130);
      // Downgraded log, no warning.
      expect(
        engine.logs
            .any((e) => e.level == 'info' && e.message.contains('内核未就绪，本次未测')),
        isTrue,
      );
      expect(
        engine.logs
            .any((e) => e.level == 'warn' && e.message.contains('测速触发失败')),
        isFalse,
      );

      // Ledger was never stamped by the refused triggers: a
      // foreground return (due-check) probes again immediately
      // instead of waiting out the pool interval. Acceptance
      // alone still does not stamp — only the groups report
      // with member coverage does — so a second return probes
      // again until that report lands, then returns go quiet.
      urlTestImpl = (_) => true;
      final int before = urlTestCalls;
      engine.setAppForeground(false);
      engine.setAppForeground(true);
      await waitFor(() => urlTestCalls > before, 'due probe after refusal');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final int accepted = urlTestCalls;
      engine.setAppForeground(false);
      engine.setAppForeground(true);
      await waitFor(
          () => urlTestCalls > accepted, 'no stamp before coverage report');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
        KernelGroup(
          tag: 'Proxy',
          type: 'urltest',
          selected: 'HK1',
          items: <KernelGroupItem>[
            KernelGroupItem(
                tag: 'HK1',
                type: 'vless',
                urlTestDelayMs: 111,
                urlTestTimeSec: nowSec),
            KernelGroupItem(
                tag: 'JP1',
                type: 'vless',
                urlTestDelayMs: 121,
                urlTestTimeSec: nowSec),
          ],
        ),
      ]));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final int stamped = urlTestCalls;
      engine.setAppForeground(false);
      engine.setAppForeground(true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(urlTestCalls, stamped,
          reason: 'coverage report stamps the ledger');
    });

    test('partial refusal: only triggered pool members are recorded', () async {
      final dir = await Directory.systemTemp.createTemp('skylane-partial');
      addTearDown(() => dir.deleteTemp());
      final app = AppController(store: AppStore(directory: dir));
      addTearDown(app.dispose);
      app.state.manualNodes.addAll(<ProxyNode>[node('hk1'), node('jp1')]);
      app.recordLatencies(<String, int?>{'hk1': 120, 'jp1': 130});
      final int jpHistory = app.latencyOf('jp1')!.history.length;

      final engine = EngineController(
        app: app,
        store: MemoryEngineStateStore(),
        rulesetBudget: const Duration(milliseconds: 50),
      );
      addTearDown(engine.dispose);
      await Future<void>.delayed(Duration.zero);
      engine.setProfile(engine.profile.copyWith(
        pools: <ExitPool>[
          ExitPool(id: 'pool-a', name: 'PoolA', nodeIds: <String>['hk1']),
          ExitPool(id: 'pool-b', name: 'PoolB', nodeIds: <String>['jp1']),
        ],
        finalPoolId: 'pool-a',
      ));
      // PoolB's trigger refuses; PoolA's lands but never reports.
      urlTestImpl = (tag) => !tag.contains('PoolB');
      expect(await engine.connect(), isTrue);
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      sendFirstFrames(engine);
      await waitFor(() => urlTestCalls >= 1, 'connect exit probe');

      final Map<String, int?> result = await engine.urlTestPools(
        <String>{'pool-a', 'pool-b'},
        timeout: const Duration(milliseconds: 300),
      );
      // Triggered-but-unreported hk1 is a real timeout entry;
      // untriggered jp1 is absent and its latency untouched.
      expect(result.keys, contains('hk1'));
      expect(result['hk1'], isNull);
      expect(result.keys, isNot(contains('jp1')));
      expect(app.latencyOf('jp1')?.latencyMs, 130);
      expect(app.latencyOf('jp1')?.history.length, jpHistory);
    });

    test('wedged trigger RPC times out as not landed, sweep returns', () async {
      final dir = await Directory.systemTemp.createTemp('skylane-wedged');
      addTearDown(() => dir.deleteTemp());
      final app = AppController(store: AppStore(directory: dir));
      addTearDown(app.dispose);
      app.state.manualNodes.add(node('hk1'));
      app.recordLatencies(<String, int?>{'hk1': 120});
      final engine = EngineController(
        app: app,
        store: MemoryEngineStateStore(),
        rulesetBudget: const Duration(milliseconds: 50),
      );
      addTearDown(engine.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(await engine.connect(), isTrue);
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      sendFirstFrames(engine);
      await waitFor(() => urlTestCalls >= 1, 'connect exit probe');
      // From now the RPC never answers.
      urlTestImpl = (_) => Completer<bool>().future;
      final Map<String, int?> result =
          await engine.urlTestAll(timeout: const Duration(milliseconds: 300));
      expect(result, isEmpty);
      expect(app.latencyOf('hk1')?.latencyMs, 120);
    });
  });

  group('[stage] log aggregation + downgrade', () {
    test('localDNS exchanges merge across bytes/fd/gen and levels', () {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'warn', '[stage] localDNS exchange bytes=120 fd=7 gen=1', 0));
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'info', '[stage] localDNS exchange bytes=9999 fd=9 gen=2', 0));
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'debug', '[stage] localDNS exchange bytes 55 fd 3', 0));
      final List<EngineLogEntry> dns = engine.logs
          .where((e) => e.message.contains('localDNS exchange'))
          .toList();
      expect(dns, hasLength(1));
      expect(dns.single.count, 3);
      expect(dns.single.level, isNot('warn'));
      expect(engine.notifications, isEmpty);
      expect(engine.importantErrorCount, 0);
    });

    test('stage volatile fields normalize; real error counts once', () {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'warn',
          '[stage] startOrReloadService returned '
              'configBytes=1234 totalLines=56 gen=1 fd=3',
          0));
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'info',
          '[stage] startOrReloadService returned '
              'configBytes=9876 totalLines=99 gen=2 fd=8',
          0));
      final List<EngineLogEntry> stage = engine.logs
          .where((e) => e.message.contains('startOrReloadService'))
          .toList();
      expect(stage, hasLength(1));
      expect(stage.single.count, 2);
      expect(stage.single.level, 'info');
      // A genuine error still lands and counts exactly once,
      // even repeated with different volatile fields.
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'error', '[stage] kernel exploded gen=1 fd=3', 0));
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'error', '[stage] kernel exploded gen=2 fd=9', 0));
      expect(engine.importantErrorCount, 1);
      expect(
        engine.logs
            .where((e) => e.message.contains('kernel exploded'))
            .single
            .count,
        2,
      );
    });

    test('persisted benign stage warnings restore downgraded + merged',
        () async {
      final store = MemoryEngineStateStore();
      Map<String, dynamic> entry(String level, String message, int minute) =>
          <String, dynamic>{
            'at': DateTime(2026, 12, 30, 3, minute).toIso8601String(),
            'level': level,
            'message': message,
          };
      await store.save(<String, dynamic>{
        'logs': <Map<String, dynamic>>[
          entry('warn', '[stage] startOrReloadService returned gen=1', 1),
          entry('warn', '[stage] stable run ok', 2),
          entry('warn', '[stage] openTun establish ok fd=12', 3),
          entry('warn', '[stage] logClient connected', 4),
          entry('warn', '[stage] logClient ready', 5),
          entry('warn', '[stage] watchdog fired state=running gen=2', 6),
          entry('warn', '[stage] localDNS exchange bytes=120', 7),
          entry('warn', '[stage] localDNS exchange bytes=8888', 8),
          entry('warn', '规则集更新失败，将重试', 9),
          entry('error', '[core] FATAL kernel exploded', 10),
        ],
      });
      final engine = EngineController(store: store);
      addTearDown(engine.dispose);
      await engine.load();
      final List<EngineLogEntry> stage =
          engine.logs.where((e) => e.message.contains('[stage]')).toList();
      expect(stage.where((e) => e.level == 'warn'), isEmpty,
          reason: 'old benign warnings must not linger');
      final List<EngineLogEntry> dns =
          stage.where((e) => e.message.contains('localDNS exchange')).toList();
      expect(dns, hasLength(1));
      expect(dns.single.count, 2);
      expect(dns.single.level, 'debug');
      // Real warning / error survive untouched; badge unchanged.
      expect(
        engine.logs.any((e) => e.level == 'warn' && e.message.contains('规则集')),
        isTrue,
      );
      expect(engine.importantErrorCount, 1);
      expect(
        engine.notifications.any((e) => e.message.contains('[stage]')),
        isFalse,
      );
    });
  });

  group('insights 未上报 vs true zero', () {
    Future<void> pumpPage(
      WidgetTester tester,
      EngineController engine, {
      String language = SkyLanguage.zhHans,
    }) async {
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        SkyL10n(
          language: language,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(body: InsightsPage(engine: engine)),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('connected without status frame says waiting, not 0 B',
        (tester) async {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      expect(engine.connected, isTrue);
      expect(engine.lastTraffic, isNull);
      expect(engine.insights.trafficReported, isFalse);
      await pumpPage(tester, engine);
      expect(find.textContaining('等待内核上报流量'), findsOneWidget);
      expect(find.textContaining('统计订阅未接通'), findsWidgets);
      expect(find.textContaining('本次 0 B'), findsNothing);
      expect(find.textContaining('暂无去向数据'), findsNothing);

      // First status frame reports a true zero: ordinary zero
      // copy returns.
      engine.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
        uplinkBytes: 0,
        downlinkBytes: 0,
        uplinkBps: 0,
        downlinkBps: 0,
      )));
      await tester.pump();
      expect(engine.insights.trafficReported, isTrue);
      expect(find.textContaining('暂无活动连接'), findsOneWidget);
      expect(find.textContaining('本次 0 B'), findsNothing);
      expect(find.textContaining('暂无去向数据'), findsNothing);
      expect(find.textContaining('等待内核上报'), findsNothing);

      // Reconnect: lastTraffic is stale from the old session,
      // but no frame for the new one yet — waiting again.
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.stopped, null));
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      await tester.pump();
      expect(engine.lastTraffic, isNotNull);
      expect(engine.insights.trafficReported, isFalse);
      expect(find.textContaining('等待内核上报流量'), findsOneWidget);
      expect(find.textContaining('本次 0 B'), findsNothing);
      // Stop so the onOpen stream-wait timer is cancelled.
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.stopped, null));
      await tester.pump();
    });

    testWidgets('english waiting copy', (tester) async {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      await pumpPage(tester, engine, language: SkyLanguage.english);
      expect(find.textContaining('Waiting for core traffic report'),
          findsOneWidget);
      expect(find.textContaining('Stats subscription not connected'),
          findsWidgets);
      expect(find.textContaining('0 B this session'), findsNothing);
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.stopped, null));
      await tester.pump();
    });
  });
}
