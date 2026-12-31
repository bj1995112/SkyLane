// Home scroll performance regression: while connected, kernel
// log/connection/traffic notifications must not rebuild home
// cards whose data did not change, must not rebuild offstage
// tab pages, and the per-tick pool/tag lookups must not rescan
// every node on every call.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_shell.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/widgets/network_card.dart';

List<ProxyNode> _nodes(int count) => <ProxyNode>[
      for (int i = 0; i < count; i++)
        ProxyNode(
          id: 'node-$i',
          name: '节点 $i',
          protocol: ProxyProtocol.vless,
          server: 'host$i.example.com',
          port: 443,
          uuid: '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
          region: 'HK',
          subscriptionId: 'sub-1',
        ),
    ];

/// Counts dirty-widget rebuilds by widget type name while
/// installed (debug-only hook; tests run in debug).
class _RebuildCounter {
  final Map<String, int> counts = <String, int>{};

  void install() {
    debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
      final String name = e.widget.runtimeType.toString();
      counts[name] = (counts[name] ?? 0) + 1;
    };
  }

  void uninstall() => debugOnRebuildDirtyWidget = null;
  void reset() => counts.clear();
  int of(String name) => counts[name] ?? 0;
}

void main() {
  test('pool/tag lookups stay correct and do not rescan per call', () {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    engine.setNodes(_nodes(600));
    final List<ExitPool> pools = engine.profile.pools;
    expect(pools, isNotEmpty);

    // Warm up (first call may build caches).
    for (final ExitPool pool in pools) {
      engine.kernelSelectedNodeId(pool);
      engine.poolMembers(pool);
    }
    final Stopwatch sw = Stopwatch()..start();
    int members = 0;
    for (int round = 0; round < 50; round++) {
      for (final ExitPool pool in pools) {
        engine.kernelSelectedNodeId(pool);
        engine.kernelSelectedTag(pool);
        members += engine.poolMembers(pool).length;
        engine.currentExitOf(pool);
      }
    }
    sw.stop();
    // ignore: avoid_print
    print('pool/tag hot path: ${pools.length} pools x50 rounds, '
        '600 nodes, ${sw.elapsedMilliseconds} ms');
    expect(members, greaterThan(0));
    // Generous ceiling: the uncached path rescans 600 nodes per
    // lookup (compileTags + poolCandidates) and takes seconds
    // here; cached lookups finish in well under this.
    expect(sw.elapsedMilliseconds, lessThan(1500));
    engine.dispose();
    controller.dispose();
  });

  testWidgets('log-only notifications do not rebuild home cards',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    final List<ProxyNode> nodes = _nodes(120);
    engine.setNodes(nodes);
    final List<ExitNode> exits = <ExitNode>[
      for (final ProxyNode n in nodes) exitNodeOf(n, sourceName: '测试'),
    ];
    controller.setHomeTrafficCollapsed(false);
    tester.view.physicalSize = const Size(780, 9000);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: DashboardPage(
            engine: engine,
            controller: controller,
            exits: exits,
            selectedExit: exits.first,
            onToggleConnection: () async {},
            onExitSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(NetworkCard), findsOneWidget);

    final _RebuildCounter counter = _RebuildCounter()..install();
    addTearDown(counter.uninstall);
    // Simulate connected-state log chatter: each batch coalesces
    // into one engine notify (300 ms), then the dashboard card
    // tick fires (400 ms). No card data changes.
    for (int i = 0; i < 5; i++) {
      engine.debugIngestKernelEvent(
          KernelLogEvent('info', 'connection opened $i', 0));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 450));
    }
    // ignore: avoid_print
    print('rebuilds on 5 log-only notifies: ${counter.counts}');
    expect(counter.of('NetworkCard'), 0,
        reason: 'network card data did not change');
    expect(counter.of('TrafficPacketRiver'), 0,
        reason: 'traffic/session card data did not change');

    // A real traffic sample still updates the traffic card.
    counter.reset();
    engine.debugIngestKernelEvent(const KernelTrafficEvent(TrafficStats(
      uplinkBytes: 2048,
      downlinkBytes: 4096,
      uplinkBps: 1024,
      downlinkBps: 2048,
      connectionsIn: 3,
      connectionsOut: 3,
    )));
    await tester.pump(const Duration(milliseconds: 500));
    expect(counter.of('SkyCard'), greaterThan(0),
        reason: 'traffic card must refresh on a traffic sample');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('offstage tab pages do not rebuild on engine notifies',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    engine.setNodes(_nodes(120));
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppShell(appController: controller, engine: engine),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    // Visit proxy + strategy so both stay mounted in the stack,
    // then return home (the reported scroll scenario).
    await tester.tap(find.byIcon(Icons.swap_horiz_outlined));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byIcon(Icons.alt_route_outlined));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byIcon(Icons.insights_outlined));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byIcon(Icons.home_outlined));
    await tester.pump(const Duration(milliseconds: 600));

    final _RebuildCounter counter = _RebuildCounter()..install();
    addTearDown(counter.uninstall);
    final Stopwatch sw = Stopwatch()..start();
    for (int i = 0; i < 5; i++) {
      engine.debugIngestKernelEvent(
          KernelLogEvent('info', 'connection opened $i', 0));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 450));
    }
    sw.stop();
    // ignore: avoid_print
    print('offstage rebuilds on 5 log-only notifies: '
        'StrategyPage=${counter.of('StrategyPage')} '
        'SubscriptionsPage=${counter.of('SubscriptionsPage')} '
        '(${sw.elapsedMilliseconds} ms wall)');
    expect(counter.of('StrategyPage'), 0,
        reason: 'strategy page is offstage; rebuild on activation');
    expect(counter.of('SubscriptionsPage'), 0,
        reason: 'proxy page is offstage; rebuild on activation');
    expect(counter.of('InsightsPage'), 0,
        reason: 'insights page is offstage; rebuild on activation');

    // A latency record is a structural shell change (exit
    // labels move): the shell rebuilds, but offstage pages
    // whose inputs did not change must not rebuild with it.
    counter.reset();
    controller.recordLatencies(<String, int?>{'node-1': 50});
    await tester.pump(const Duration(milliseconds: 500));
    // ignore: avoid_print
    print('offstage rebuilds on latency record: '
        'StrategyPage=${counter.of('StrategyPage')} '
        'SubscriptionsPage=${counter.of('SubscriptionsPage')} '
        'InsightsPage=${counter.of('InsightsPage')}');
    expect(counter.of('StrategyPage'), 0);
    expect(counter.of('SubscriptionsPage'), 0);
    expect(counter.of('InsightsPage'), 0);

    // Switching back still shows fresh content (deferred rebuild
    // lands on activation, not lost).
    await tester.tap(find.byIcon(Icons.swap_horiz_outlined));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(Scrollable), findsWidgets);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });
}
