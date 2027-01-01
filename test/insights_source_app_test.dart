/// Source-app attribution （洞察来源应用 全链路）: compiler emits
/// route.find_process, connection events carry source/inbound/
/// user/processInfo through the engine (active, closed,
/// destination sourceApps, per-app session buckets), and the
/// insights page shows/searches/copies the source app, with
/// SkyLane-internal / LAN-device / 未识别 kept distinct.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/insights_page.dart';

KernelConnectionEvent ev({
  int type = 0,
  String id = 'c1',
  String domain = 'video.example.com',
  String outbound = 'direct',
  List<String> chain = const <String>[],
  int up = 100,
  int down = 900,
  String source = '172.19.0.2:51000',
  String inbound = 'tun-in',
  String inboundType = 'tun',
  String user = '',
  KernelProcessInfo processInfo = const KernelProcessInfo(
    processId: 4242,
    userId: 10234,
    packageNames: <String>['com.tencent.mm'],
    appNames: <String>['微信'],
  ),
}) =>
    KernelConnectionEvent(
      type: type,
      id: id,
      uplinkDelta: up,
      downlinkDelta: down,
      outbound: outbound,
      outboundType: outbound == 'direct' ? 'direct' : 'selector',
      rule: '',
      domain: domain,
      destination: '$domain:443',
      network: 'tcp',
      chain: chain,
      source: source,
      inbound: inbound,
      inboundType: inboundType,
      user: user,
      processInfo: processInfo,
    );

void main() {
  group('compiler', () {
    test('route.find_process is always on', () {
      final Map<String, dynamic> config =
          compileConfig(recommendedProfile(), const []);
      expect((config['route'] as Map)['find_process'], isTrue);
    });
  });

  group('ConnectionOrigin classification', () {
    test('TUN package is a real app', () {
      final ConnectionOrigin origin = ConnectionOrigin.fromEvent(ev());
      expect(origin.kind, ConnectionSourceKind.app);
      expect(origin.appName, '微信');
      expect(origin.packageName, 'com.tencent.mm');
      expect(origin.key, 'app:com.tencent.mm');
    });

    test('reserved users and own package are SkyLane internal', () {
      for (final String user in <String>['skylane-local', 'probe-pool1']) {
        final ConnectionOrigin origin = ConnectionOrigin.fromEvent(ev(
          inbound: 'mixed-in',
          inboundType: 'mixed',
          source: '127.0.0.1:51000',
          user: user,
          processInfo: const KernelProcessInfo(),
        ));
        expect(origin.kind, ConnectionSourceKind.internal, reason: user);
      }
      final ConnectionOrigin own = ConnectionOrigin.fromEvent(ev(
        processInfo: const KernelProcessInfo(
          packageNames: <String>['com.skylane.app'],
        ),
      ));
      expect(own.kind, ConnectionSourceKind.internal);
    });

    test('LAN inbound / LAN credential is a device', () {
      final ConnectionOrigin lanIn = ConnectionOrigin.fromEvent(ev(
        inbound: 'lan-in',
        inboundType: 'mixed',
        source: '192.168.1.8:51000',
        user: 'home',
        processInfo: const KernelProcessInfo(),
      ));
      expect(lanIn.kind, ConnectionSourceKind.lanDevice);
      expect(lanIn.key, 'lan:192.168.1.8');
      final ConnectionOrigin shared = ConnectionOrigin.fromEvent(ev(
        inbound: 'mixed-in',
        inboundType: 'mixed',
        source: '192.168.1.9:51000',
        user: 'home',
        processInfo: const KernelProcessInfo(),
      ));
      expect(shared.kind, ConnectionSourceKind.lanDevice);
    });

    test('unidentified stays split by entry point', () {
      final ConnectionOrigin tun = ConnectionOrigin.fromEvent(
          ev(processInfo: const KernelProcessInfo()));
      final ConnectionOrigin proxy = ConnectionOrigin.fromEvent(ev(
        inbound: 'mixed-in',
        inboundType: 'mixed',
        source: '127.0.0.1:51000',
        processInfo: const KernelProcessInfo(),
      ));
      final ConnectionOrigin bare = ConnectionOrigin.fromEvent(ev(
        inbound: '',
        inboundType: '',
        source: '',
        processInfo: const KernelProcessInfo(),
      ));
      expect(tun.kind, ConnectionSourceKind.unidentified);
      expect(tun.key, 'unknown:tun');
      expect(proxy.key, 'unknown:proxy');
      expect(bare.key, 'unknown:entry');
    });
  });

  group('engine aggregation', () {
    test('active, destination and per-app keep the source app', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[
        ev(outbound: 'HK 01', chain: const <String>['HK 01', 'AI池']),
      ]));
      final ActiveConnection active = engine.activeConnectionList.single;
      expect(active.origin.appName, '微信');
      expect(active.origin.packageName, 'com.tencent.mm');

      final SessionDestination dest = engine.sessionDestinations.single;
      expect(dest.sourceApps.single.packageName, 'com.tencent.mm');

      final SessionAppTraffic app = engine.sessionAppTraffic.single;
      expect(app.origin.appName, '微信');
      expect(app.connections, 1);
      expect(app.liveConnections, 1);
      expect(app.totalBytes, 1000);
      expect(app.outbounds, <String>['HK 01']);
      expect(app.routeOutbounds, <String>['AI池']);
      expect(app.destinations, <String>['video.example.com']);
    });

    test('late identification moves bytes out of the unknown bucket', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[
        ev(processInfo: const KernelProcessInfo()),
      ]));
      expect(engine.sessionAppTraffic.single.origin.key, 'unknown:tun');
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[
        ev(type: 1, up: 0, down: 500),
      ]));
      final SessionAppTraffic app = engine.sessionAppTraffic.single;
      expect(app.origin.packageName, 'com.tencent.mm');
      expect(app.connections, 1);
      expect(app.totalBytes, 1500);
      expect(engine.sessionDestinations.single.sourceApps.single.packageName,
          'com.tencent.mm');
      expect(engine.activeConnectionList.single.origin.appName, '微信');
    });

    test('closing event without processInfo keeps the source app', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[
        ev(),
        ev(
          type: 2,
          up: 0,
          down: 100,
          source: '',
          inbound: '',
          inboundType: '',
          processInfo: const KernelProcessInfo(),
        ),
      ]));
      final ClosedConnection closed = engine.recentClosedConnections.single;
      expect(closed.origin.appName, '微信');
      expect(closed.origin.packageName, 'com.tencent.mm');
      expect(closed.totalBytes, 1100);
      expect(engine.sessionAppTraffic.single.totalBytes, 1100);
      expect(engine.sessionAppTraffic.single.liveConnections, 0);
      expect(engine.sessionDestinations.single.sourceApps.single.appName, '微信');
    });

    test('internal and LAN traffic get their own buckets', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[
        ev(
          id: 'internal',
          domain: 'sub.example.com',
          inbound: 'mixed-in',
          inboundType: 'mixed',
          source: '127.0.0.1:51001',
          user: 'skylane-local',
          processInfo: const KernelProcessInfo(),
        ),
        ev(
          id: 'lan',
          domain: 'tv.example.com',
          inbound: 'lan-in',
          inboundType: 'mixed',
          source: '192.168.1.8:51002',
          user: 'home',
          processInfo: const KernelProcessInfo(),
        ),
      ]));
      final Map<String, SessionAppTraffic> byKey = <String, SessionAppTraffic>{
        for (final SessionAppTraffic a in engine.sessionAppTraffic)
          a.origin.key: a,
      };
      expect(byKey.keys, containsAll(<String>['internal', 'lan:192.168.1.8']));
      expect(byKey['internal']!.origin.kind, ConnectionSourceKind.internal);
      expect(byKey['lan:192.168.1.8']!.origin.kind,
          ConnectionSourceKind.lanDevice);
    });
  });

  group('insights page', () {
    Future<EngineController> pumpPage(WidgetTester tester) async {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      final String poolName = engine.profile.pools.first.name;
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[
        ev(outbound: poolName, chain: <String>[poolName, poolName]),
        ev(
          id: 'internal',
          domain: 'sub.example.com',
          inbound: 'mixed-in',
          inboundType: 'mixed',
          source: '127.0.0.1:51001',
          user: 'skylane-local',
          processInfo: const KernelProcessInfo(),
        ),
      ]));
      tester.view.physicalSize = const Size(900, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: InsightsPage(engine: engine)),
      ));
      await tester.pump();
      // 现在卡默认折叠：展开看完整内容（外部跳转已展开时不误折）。
      if (find.byKey(const ValueKey<String>('insights-now-summary'))
          .evaluate()
          .isNotEmpty) {
        await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
        await tester.pump();
      }
      return engine;
    }

    testWidgets('destination and connection rows name the source app',
        (tester) async {
      await pumpPage(tester);
      // Destination row carries 来源 微信（包名）.
      expect(find.textContaining('微信（com.tencent.mm）'), findsWidgets);
      expect(find.textContaining('SkyLane 内部'), findsWidgets);
      await tester.tap(find.text('连接 2'));
      await tester.pump();
      expect(find.textContaining('微信（com.tencent.mm）'), findsOneWidget);
      // Search by package name filters to that app's connection.
      await tester.enterText(find.byType(TextField).first, 'com.tencent');
      await tester.pump();
      expect(find.textContaining('video.example.com'), findsWidgets);
      expect(find.textContaining('sub.example.com'), findsNothing);
    });

    testWidgets('by-app view, detail sheet and copy carry the source',
        (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      await pumpPage(tester);
      await tester.tap(find.textContaining('按应用'));
      await tester.pump();
      expect(find.text('微信'), findsOneWidget);
      expect(find.textContaining('com.tencent.mm'), findsWidgets);
      expect(find.textContaining('策略 '), findsWidgets);
      expect(find.text('SkyLane 内部'), findsWidgets);
      // Search by app name.
      await tester.enterText(find.byType(TextField).first, '微信');
      await tester.pump();
      expect(find.text('SkyLane 内部'), findsNothing);
      await tester.enterText(find.byType(TextField).first, '');
      await tester.pump();
      await tester.tap(find.text('微信'));
      await tester.pumpAndSettle();
      expect(find.textContaining('命中策略'), findsWidgets);
      expect(find.text('加入规则'), findsOneWidget);
      await tester.tap(find.text('高级信息'));
      await tester.pumpAndSettle();
      expect(find.textContaining('包名'), findsWidgets);
      await tester.tap(find.text('复制详情'));
      await tester.pump();
      expect(copied, contains('微信'));
      expect(copied, contains('com.tencent.mm'));
    });

    testWidgets('closed row keeps the source app', (tester) async {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.debugIngestKernelEvent(
          KernelConnectionsEvent(<KernelConnectionEvent>[
        ev(),
        ev(
          type: 2,
          up: 0,
          down: 0,
          source: '',
          inbound: '',
          inboundType: '',
          processInfo: const KernelProcessInfo(),
        ),
      ]));
      tester.view.physicalSize = const Size(900, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: InsightsPage(engine: engine)),
      ));
      await tester.pump();
      // 现在卡默认折叠：展开看完整内容（外部跳转已展开时不误折）。
      if (find.byKey(const ValueKey<String>('insights-now-summary'))
          .evaluate()
          .isNotEmpty) {
        await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
        await tester.pump();
      }
      await tester.tap(find.text('连接 0'));
      await tester.pump();
      await tester.tap(find.textContaining('已关闭 1'));
      await tester.pump();
      expect(find.textContaining('微信（com.tencent.mm）'), findsOneWidget);
    });
  });
}
