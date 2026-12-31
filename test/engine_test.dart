/// Engine route (B) tests: compiler key fields, preset/pool editing,
/// rule-set updater (local + HTTP against a loopback server), and the
/// connection error state when the kernel is not merged.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/core/ruleset_updater.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'temp_dir_cleanup.dart';

ProxyNode node(String id, String name, {String? region}) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      region: region,
      options: const <String, dynamic>{'tls': true},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('compiler key fields', () {
    final nodes = <ProxyNode>[
      node('hk1', 'HK 01', region: 'HK'),
      node('jp1', 'JP 01', region: 'JP'),
    ];

    test('recommended profile: inbounds, dns, route, rule-sets', () {
      final config = compileConfig(recommendedProfile(), nodes);

      final inbounds = config['inbounds'] as List;
      expect(inbounds.map((e) => (e as Map)['type']),
          containsAll(<String>['tun', 'mixed']));

      final dns = config['dns'] as Map;
      expect(dns['final'], 'dns-remote');
      final servers = dns['servers'] as List;
      expect(servers.map((e) => (e as Map)['tag']),
          containsAll(<String>['dns-remote', 'dns-direct', 'dns-fake']));

      final route = config['route'] as Map;
      expect(route['final'], 'Proxy');
      expect(route['auto_detect_interface'], isTrue);
      final ruleSets = route['rule_set'] as List;
      expect(ruleSets, hasLength(25));
      for (final raw in ruleSets) {
        final ref = raw as Map;
        expect(ref['type'], 'remote');
        expect(ref['format'], 'binary');
        expect(ref['url'], endsWith('.srs'));
        expect((ref['http_client'] as Map)['detour'], 'Proxy');
        expect(ref['update_interval'], '168h');
      }

      final rules = route['rules'] as List;
      expect((rules.first as Map)['action'], 'sniff');
      expect(
        rules.any((r) => (r as Map)['action'] == 'hijack-dns'),
        isTrue,
      );
      expect(
        rules.any((r) =>
            (r as Map)['action'] == 'reject' &&
            ((r['rule_set'] as List?)?.contains('geosite-category-ads-all') ??
                false)),
        isTrue,
      );
    });

    test('pool compiles to urltest by default, selector when manual', () {
      final auto = compileConfig(recommendedProfile(), nodes);
      final autoPool = (auto['outbounds'] as List)
          .firstWhere((o) => (o as Map)['tag'] == 'Proxy') as Map;
      expect(autoPool['type'], 'urltest');
      expect(autoPool['outbounds'], containsAll(<String>['HK 01', 'JP 01']));

      final manualProfile = recommendedProfile().copyWith(
        policies: recommendedProfile()
            .policies
            .map((p) => p.poolId == 'pool-proxy'
                ? p.copyWith(
                    selectorType: SelectorType.manual,
                    selectedNodeId: 'jp1',
                  )
                : p)
            .toList(),
      );
      final manual = compileConfig(manualProfile, nodes);
      // Simple group model: manual pins are direct node routes;
      // the shared pool stays urltest and no clone group exists.
      final manualPool = (manual['outbounds'] as List)
          .firstWhere((o) => (o as Map)['tag'] == 'Proxy') as Map;
      expect(manualPool['type'], 'urltest');
      expect(
          (manual['outbounds'] as List)
              .where((o) => ((o as Map)['tag'] as String).contains('·')),
          isEmpty);
    });

    test('empty pool emits no outbound; direct profile final', () {
      final config = compileConfig(recommendedProfile(), const []);
      expect(
          (config['outbounds'] as List)
              .where((o) => (o as Map)['tag'] == 'Proxy'),
          isEmpty);

      final direct = compileConfig(directProfile(), nodes);
      expect((direct['route'] as Map)['final'], 'direct');
    });

    test('locally cached rule-set compiles as local, URL kept on model', () {
      final profile = recommendedProfile().copyWith(
        ruleSets: recommendedProfile()
            .ruleSets
            .map((r) => r.tag == 'geosite-cn'
                ? r.copyWith(path: '/data/rulesets/geosite-cn.srs')
                : r)
            .toList(),
      );
      final config = compileConfig(profile, nodes);
      final ruleSets = (config['route'] as Map)['rule_set'] as List;
      final cn =
          ruleSets.firstWhere((r) => (r as Map)['tag'] == 'geosite-cn') as Map;
      expect(cn['type'], 'local');
      expect(cn['path'], '/data/rulesets/geosite-cn.srs');
      expect(cn.containsKey('url'), isFalse);
    });

    test(
        'disabled rule-set is omitted and its rule dropped, not '
        'turned into match-all', () {
      final profile = recommendedProfile().copyWith(
        ruleSets: recommendedProfile()
            .ruleSets
            .map((r) => r.tag == 'geosite-category-ads-all'
                ? r.copyWith(enabled: false)
                : r)
            .toList(),
      );
      final config = compileConfig(profile, nodes);
      final route = config['route'] as Map;
      final ruleSets = route['rule_set'] as List;
      expect(
        ruleSets.any((r) => (r as Map)['tag'] == 'geosite-category-ads-all'),
        isFalse,
      );
      final rules = route['rules'] as List;
      // No bare reject rule (which would reject everything).
      expect(
        rules.any((r) => (r as Map)['action'] == 'reject' && r.length <= 2),
        isFalse,
      );
    });

    test('config is JSON-encodable end to end', () {
      expect(
        () => jsonEncode(compileConfig(recommendedProfile(), nodes)),
        returnsNormally,
      );
    });
  });

  group('engine controller profile editing', () {
    test('preset switch changes model and persists', () async {
      final store = MemoryEngineStateStore();
      final engine = EngineController(store: store);
      addTearDown(engine.dispose);
      // Fresh installs land on the minimal scene.
      expect(engine.activePresetId, 'preset-minimal');
      expect(engine.profile.ruleSets, hasLength(3));

      engine.selectPreset('preset-global');
      expect(engine.activePresetId, 'preset-global');
      expect(engine.profile.policies, hasLength(2));
      expect(engine.profile.ruleSets, hasLength(2));

      // Persisted state restores into a fresh controller.
      await Future<void>.delayed(Duration.zero);
      final restored = EngineController(store: store);
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.activePresetId, 'preset-global');
    });

    test('pool selector editing reaches the compiled config', () {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setNodes(<ProxyNode>[node('hk1', 'HK 01'), node('jp1', 'JP 01')]);
      // Minimal has no route policy bound to the pool; use the
      // full-template wiring for the policy-carry assertions.
      engine.selectPreset('preset-full');
      engine.setPoolSelector(
        'pool-proxy',
        selectorType: SelectorType.manual,
        selectedNodeId: 'jp1',
      );
      // v2: rules bind their own dedicated clones, so no rule
      // is bound to the template/final pool itself; editing it
      // moves only the final group, rule fields untouched.
      expect(engine.policyForPool('pool-proxy'), isNull);
      final policy = engine.profile.policies
          .firstWhere((p) => p.action.type == FlowActionType.route);
      expect(policy.hasDirectPin, isFalse);
      expect(policy.selectedNodeId, isNull);
      expect(policy.poolId, isNot('pool-proxy'));

      final config = compileConfig(engine.profile, engine.nodes);
      final pool = (config['outbounds'] as List)
          .firstWhere((o) => (o as Map)['tag'] == 'Proxy') as Map;
      expect(pool['type'], 'selector');
      expect(pool['default'], 'JP 01');

      // Selector choice survives a preset switch (carry-over by pool),
      // including 全局代理 whose final pool has no bound policy.
      engine.selectPreset('preset-global');
      expect(engine.profile.poolById('pool-proxy')?.selectedNodeId, 'jp1');
      expect(engine.profile.poolById('pool-proxy')?.selectorType,
          SelectorType.manual);
      final globalConfig = compileConfig(engine.profile, engine.nodes);
      final globalPool = (globalConfig['outbounds'] as List)
          .firstWhere((o) => (o as Map)['tag'] == 'Proxy') as Map;
      expect(globalPool['type'], 'selector');
      expect(globalPool['default'], 'JP 01');
    });

    test('ansi codes stripped; notifications exclude core info', () {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'info', '[core] \x1B[36mINFO\x1B[0m[0147] router: ok', 0));
      engine.debugIngestKernelEvent(
          const KernelLogEvent('warn', '[core] [33mWARN[0m slow', 0));
      engine.debugIngestKernelEvent(const KernelLogEvent('info', '已连接', 0));
      expect(engine.logs.first.message, '[core] INFO[0147] router: ok');
      expect(engine.logs[1].message, '[core] WARN slow');
      // Core info stays in logs only; warn + app events notify.
      expect(engine.notifications.map((e) => e.message),
          <String>['[core] WARN slow', '已连接']);
    });

    test('repeated connection refused aggregates, no badge/notify', () {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      for (int i = 0; i < 5; i++) {
        engine.debugIngestKernelEvent(KernelLogEvent(
            'error',
            '[core] ERROR[000${i + 5}] [${1000 + i} 332ms] connection: '
                'open connection to 36.155.230.28:63861 using '
                'outbound/direct[direct]: dial wlan0 (23): dial tcp '
                '36.155.230.28:63861: connect: connection refused',
            0));
      }
      // Same target + error merges into one counted entry.
      final refused = engine.logs
          .where((e) => e.message.contains('connection refused'))
          .toList();
      expect(refused.length, 1);
      expect(refused.single.count, 5);
      // Routine refusal: log only, not notifications, no badge.
      expect(engine.notifications, isEmpty);
      expect(engine.importantErrorCount, 0);
      expect(engine.insights.errorCount, 0);
      // A different port is a different target: separate entry,
      // still routine.
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'error',
          '[core] ERROR[0010] [2000 331ms] connection: open connection '
              'to 36.155.230.28:53861 using outbound/direct[direct]: '
              'dial tcp 36.155.230.28:53861: connect: connection refused',
          0));
      expect(
          engine.logs
              .where((e) => e.message.contains('connection refused'))
              .length,
          2);
      expect(engine.importantErrorCount, 0);
      // A real kernel error notifies and counts once even repeated.
      for (int i = 0; i < 3; i++) {
        engine.debugIngestKernelEvent(KernelLogEvent(
            'error', '[core] ERROR[002$i] start service: bad config', 0));
      }
      expect(engine.importantErrorCount, 1);
      expect(engine.notifications.length, 1);
      expect(engine.notifications.single.count, 3);
      // JSON round-trip keeps the aggregate count.
      final restored =
          EngineLogEntry.fromJson(engine.notifications.single.toJson());
      expect(restored.count, 3);
    });

    test('debug/trace core lines dropped unless verbose', () {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'info', '[core] DEBUG[0118] router: match[0] => sniff', 0));
      engine.debugIngestKernelEvent(const KernelLogEvent(
          'trace', '[core] TRACE[0126] connection: closed', 0));
      engine.debugIngestKernelEvent(
          const KernelLogEvent('info', '[core] INFO[0118] router: ok', 0));
      expect(engine.logs.map((e) => e.message),
          <String>['[core] INFO[0118] router: ok']);
    });

    test('connection events aggregate hits per outbound', () {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      KernelConnectionEvent ev(
              int type, String id, int up, int down, String outbound) =>
          KernelConnectionEvent(
            type: type,
            id: id,
            uplinkDelta: up,
            downlinkDelta: down,
            outbound: outbound,
            outboundType: 'selector',
            rule: 'rule_set=geosite-cn',
            domain: 'example.com',
            destination: 'example.com:443',
            network: 'tcp',
          );
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[
        ev(0, 'a', 100, 200, 'HK 01'),
        ev(0, 'b', 0, 50, 'direct'),
        ev(1, 'a', 10, 20, 'HK 01'),
        ev(2, 'b', 5, 5, 'direct'),
      ]));
      expect(engine.activeConnections, 1);
      final hits = engine.outboundHits;
      expect(hits.first.outbound, 'HK 01');
      expect(hits.first.connections, 1);
      expect(hits.first.uplinkBytes, 110);
      expect(hits.first.downlinkBytes, 220);
      expect(hits.last.outbound, 'direct');
    });

    test('active connection list aggregates domain/outbound/bytes', () {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      KernelConnectionEvent ev(int type, String id, int up, int down,
              String domain, String outbound) =>
          KernelConnectionEvent(
            type: type,
            id: id,
            uplinkDelta: up,
            downlinkDelta: down,
            outbound: outbound,
            outboundType: 'selector',
            rule: '',
            domain: domain,
            destination: '$domain:443',
            network: 'tcp',
          );
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[
        ev(0, 'a', 100, 200, 'a.example.com', 'HK 01'),
        ev(0, 'b', 0, 50, 'b.example.com', 'direct'),
        ev(1, 'a', 10, 20, 'a.example.com', 'HK 01'),
        // Update for an unseen id still joins the active list.
        ev(1, 'c', 1, 2, 'c.example.com', 'HK 01'),
        ev(2, 'b', 5, 5, 'b.example.com', 'direct'),
      ]));
      final list = engine.activeConnectionList;
      expect(engine.activeConnections, 2);
      expect(list.first.host, 'a.example.com');
      expect(list.first.outbound, 'HK 01');
      expect(list.first.uplinkBytes, 110);
      expect(list.first.downlinkBytes, 220);
      expect(list.last.host, 'c.example.com');
      // Stopping the kernel clears the live list.
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.stopped, null));
      expect(engine.activeConnectionList, isEmpty);
    });

    test('connection counts and CPU come from traffic samples', () {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      // Not connected: counts are null (not a fake 0), CPU unknown.
      expect(engine.connectionsIn, isNull);
      expect(engine.cpuPercent, isNull);
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      engine.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
        uplinkBytes: 10,
        downlinkBytes: 20,
        uplinkBps: 1,
        downlinkBps: 2,
        connectionsIn: 7,
        connectionsOut: 6,
        cpuPercent: 12.5,
      )));
      expect(engine.connectionsIn, 7);
      expect(engine.connectionsOut, 6);
      expect(engine.cpuPercent, 12.5);
      // A sample without CPU (first native sample) keeps the last.
      engine.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
        uplinkBytes: 11,
        downlinkBytes: 21,
        uplinkBps: 1,
        downlinkBps: 1,
        connectionsIn: 8,
        connectionsOut: 8,
      )));
      expect(engine.connectionsIn, 8);
      expect(engine.cpuPercent, 12.5);
    });

    test('connect without nodes is an explicit error, not fake success',
        () async {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      final ok = await engine.connect();
      expect(ok, isFalse);
      expect(engine.kernelState, KernelState.error);
      expect(engine.connected, isFalse);
      expect(engine.lastError, contains('尚未导入节点'));
    });

    test('kernel never reports running: watchdog errors, not hang', () async {
      const channel = MethodChannel('com.skylane.app/kernel');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        return switch (call.method) {
          'prepareVpn' => true,
          'start' => true, // accepted, but no running event ever
          'stop' => true,
          'getStatus' => <String, Object?>{
              'state': 'starting',
              'sinceEpochMs': 0,
              'coreVersion': '1.14.11',
            },
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final engine = EngineController(
        store: MemoryEngineStateStore(),
        startTimeout: const Duration(milliseconds: 100),
        rulesetBudget: const Duration(milliseconds: 100),
      );
      addTearDown(engine.dispose);
      engine.setNodes(<ProxyNode>[node('hk1', 'HK 01')]);
      final ok = await engine.connect();
      expect(ok, isTrue);
      expect(engine.kernelState, KernelState.starting);
      // Watchdog polls every 2s in production; here the deadline is
      // already past at the first poll, so allow one poll cycle.
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(engine.kernelState, KernelState.error);
      expect(engine.lastError, contains('启动超时'));
      expect(engine.connectStage, isNull);
    });

    test('vpn permission grant continues connect automatically (one tap)',
        () async {
      const channel = MethodChannel('com.skylane.app/kernel');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var startCalls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        return switch (call.method) {
          // Native side holds prepareVpn until the user decides in
          // the system dialog; simulate a delayed grant.
          'prepareVpn' => await Future<bool>.delayed(
              const Duration(milliseconds: 50), () => true),
          'start' => () {
              startCalls++;
              return true;
            }(),
          'stop' => true,
          'getStatus' => <String, Object?>{
              'state': 'starting',
              'sinceEpochMs': 0,
              'coreVersion': '1.14.11',
            },
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final engine = EngineController(
        store: MemoryEngineStateStore(),
        rulesetBudget: const Duration(milliseconds: 100),
      );
      addTearDown(engine.dispose);
      engine.setNodes(<ProxyNode>[node('hk1', 'HK 01')]);
      final ok = await engine.connect();
      expect(ok, isTrue);
      expect(startCalls, 1);
      expect(engine.kernelState, KernelState.starting);
    });

    test('vpn permission denied returns to stopped without starting', () async {
      const channel = MethodChannel('com.skylane.app/kernel');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var startCalls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        return switch (call.method) {
          'prepareVpn' => false, // user cancelled the system dialog
          'start' => () {
              startCalls++;
              return true;
            }(),
          'stop' => true,
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setNodes(<ProxyNode>[node('hk1', 'HK 01')]);
      final ok = await engine.connect();
      expect(ok, isFalse);
      expect(startCalls, 0);
      expect(engine.kernelState, KernelState.stopped);
      expect(engine.connected, isFalse);
      expect(engine.lastError, contains('授权已取消'));
      expect(engine.connectStage, isNull);
    });

    test('connect with nodes but no kernel reports kernel-not-merged',
        () async {
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setNodes(<ProxyNode>[node('hk1', 'HK 01')]);
      final ok = await engine.connect();
      expect(ok, isFalse);
      expect(engine.kernelState, KernelState.error);
      expect(engine.kernelAvailable, isFalse);
      expect(engine.lastError, contains('内核未集成'));
      expect(engine.insights.hasData, isFalse);
      expect(engine.trafficHistory, isEmpty);
    });
  });

  group('ruleset updater', () {
    // flutter_test mocks HttpClient (400s); these tests use a real
    // loopback server, so restore the real implementation.
    setUpAll(() => HttpOverrides.global = null);
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('skylane-rulesets');
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.deleteTemp();
    });

    final srsBytes = <int>[
      83,
      82,
      83,
      1,
      120,
      156,
      99,
      100,
      248,
      207,
      0,
      0,
      2,
      6,
      1,
      1
    ];

    test('verify accepts SRS magic, rejects junk', () async {
      final updater = LocalRulesetUpdater(directoryPath: tempDir.path);
      const ref = RuleSetRef(tag: 'geosite-cn', url: 'https://x/y.srs');
      expect(await updater.verify(ref, srsBytes), isTrue);
      expect(await updater.verify(ref, <int>[1, 2, 3]), isFalse);
      expect(await updater.verify(ref, const <int>[]), isFalse);
    });

    test('atomicReplace installs file and stamps version/time', () async {
      final updater = LocalRulesetUpdater(directoryPath: tempDir.path);
      const ref = RuleSetRef(tag: 'geosite-cn', url: 'https://x/y.srs');
      final after =
          await updater.atomicReplace(ref, srsBytes, version: 'etag-1');
      expect(after.path, '${tempDir.path}/geosite-cn.srs');
      expect(after.version, 'etag-1');
      expect(after.updatedAt, isNotNull);
      expect(await File(after.path!).readAsBytes(), srsBytes);
      expect(await File('${after.path}.tmp').exists(), isFalse);
    });

    test('HTTP check/download/update against loopback server', () async {
      var etag = '"v1"';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.set(HttpHeaders.etagHeader, etag);
        if (request.method == 'GET') {
          request.response.add(srsBytes);
        }
        await request.response.close();
      });
      final url = 'http://127.0.0.1:${server.port}/geosite-cn.srs';
      final updater = HttpRulesetUpdater(directoryPath: tempDir.path);
      final ref = RuleSetRef(tag: 'geosite-cn', url: url);

      final check = await updater.check(ref);
      expect(check.hasUpdate, isTrue);
      expect(check.remoteVersion, 'v1');

      final installed = await updater.update(ref);
      expect(installed.version, 'v1');
      expect(installed.path, isNotNull);
      expect(await File(installed.path!).exists(), isTrue);

      // Same ETag: no update. New ETag: update.
      expect((await updater.check(installed)).hasUpdate, isFalse);
      etag = '"v2"';
      expect((await updater.check(installed)).hasUpdate, isTrue);
      final updated = await updater.update(installed);
      expect(updated.version, 'v2');
    });

    test('updateAll isolates failures per set', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (request.uri.path.contains('bad')) {
          request.response.statusCode = HttpStatus.notFound;
        } else if (request.method == 'GET') {
          request.response.add(srsBytes);
        }
        await request.response.close();
      });
      final updater = HttpRulesetUpdater(directoryPath: tempDir.path);
      final results = await updater.updateAll(<RuleSetRef>[
        RuleSetRef(
          tag: 'geosite-cn',
          url: 'http://127.0.0.1:${server.port}/geosite-cn.srs',
        ),
        RuleSetRef(
          tag: 'geosite-bad',
          url: 'http://127.0.0.1:${server.port}/bad.srs',
        ),
        const RuleSetRef(tag: 'local-only', path: '/tmp/x.srs'),
      ]);
      expect(results, hasLength(3));
      expect(results[0].error, isNull);
      expect(results[0].ref.path, isNotNull);
      expect(results[1].error, isNotNull);
      expect(results[2].updated, isFalse);
    });

    test('updateAll downloads in parallel, preserves order', () async {
      var inFlight = 0;
      var maxInFlight = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        inFlight++;
        if (inFlight > maxInFlight) maxInFlight = inFlight;
        await Future<void>.delayed(const Duration(milliseconds: 150));
        if (request.method == 'GET') request.response.add(srsBytes);
        await request.response.close();
        inFlight--;
      });
      final updater = HttpRulesetUpdater(directoryPath: tempDir.path);
      final refs = <RuleSetRef>[
        for (var i = 0; i < 6; i++)
          RuleSetRef(
            tag: 'geosite-t$i',
            url: 'http://127.0.0.1:${server.port}/t$i.srs',
          ),
      ];
      final watch = Stopwatch()..start();
      final results = await updater.updateAll(refs, concurrency: 6);
      watch.stop();
      expect(results.map((r) => r.ref.tag), refs.map((r) => r.tag));
      expect(results.every((r) => r.error == null), isTrue);
      // Sequential would be >= 6 sets x (HEAD+GET) x 150ms = 1.8s.
      expect(watch.elapsedMilliseconds, lessThan(1200));
      expect(maxInFlight, greaterThan(1));
    });
  });
}
