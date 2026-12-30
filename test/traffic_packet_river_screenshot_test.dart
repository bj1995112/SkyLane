// Local golden harness (excluded from CI like the other
// screenshot tests): the complete home traffic card — dark
// packet-river panel, peak/average/session/duration/today/
// active stats, and the 实时进出 particle gradient card with
// every outbound bucket present.
// Run: flutter test --update-goldens \
//   test/traffic_packet_river_screenshot_test.dart
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';

Future<void> _loadFonts() async {
  final File cjk =
      File('/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
  if (!cjk.existsSync()) return;
  final Uint8List bytes = await cjk.readAsBytes();
  for (final String family in <String>[
    'Space Grotesk',
    'Inter',
    'Roboto',
    'PingFang SC',
    'sans-serif',
  ]) {
    final FontLoader loader = FontLoader(family)
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  }
  final File icons = File(
    '../../tools/flutter/bin/cache/artifacts/material_fonts/'
    'MaterialIcons-Regular.otf',
  );
  if (icons.existsSync()) {
    final Uint8List iconBytes = await icons.readAsBytes();
    final FontLoader loader = FontLoader('MaterialIcons')
      ..addFont(Future<ByteData>.value(ByteData.sublistView(iconBytes)));
    await loader.load();
  }
}

void _mockKernelChannels() {
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final String name in <String>[
    'com.skylane.app/kernel',
    'com.skylane.app/kernel_events',
  ]) {
    messenger.setMockMethodCallHandler(
      MethodChannel(name),
      (MethodCall call) async => null,
    );
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _mockKernelChannels();
    await _loadFonts();
  });

  testWidgets('traffic packet river card', (WidgetTester tester) async {
    DateTime now = DateTime(2026, 12, 31, 12);
    final AppController controller = AppController();
    controller.setHomeCards(<String>[HomeCards.trafficSession]);
    final EngineController engine = EngineController(
      app: controller,
      store: MemoryEngineStateStore(),
      clock: () => now,
    );

    engine.debugIngestKernelEvent(
      const KernelStateEvent(KernelState.running, null),
    );
    // A lively sampled window so both river lanes have depth.
    int sessionDown = 0;
    int sessionUp = 0;
    for (int i = 0; i < 28; i++) {
      final double downMbps = 14 + 10 * math.sin(i / 3.1) + (i % 5);
      final double upMbps = 2.4 + 1.6 * math.sin(i / 2.3 + 1);
      sessionDown += (downMbps * 1000000 / 8 * 2).round();
      sessionUp += (upMbps * 1000000 / 8 * 2).round();
      engine.debugIngestKernelEvent(
        KernelTrafficEvent(
          TrafficStats(
            uplinkBytes: sessionUp,
            downlinkBytes: sessionDown,
            uplinkBps: (upMbps * 1000000 / 8).round(),
            downlinkBps: (downMbps * 1000000 / 8).round(),
            connectionsIn: 13,
            connectionsOut: 13,
          ),
        ),
      );
      now = now.add(const Duration(seconds: 3));
    }

    KernelConnectionEvent conn(
      String id,
      String outbound,
      String outboundType,
      String network, {
      List<String> packages = const <String>['com.example.chat'],
      String inbound = 'tun-in',
      String inboundType = 'tun',
      String user = '',
    }) {
      return KernelConnectionEvent(
        type: 0,
        id: id,
        uplinkDelta: 4096,
        downlinkDelta: 65536,
        outbound: outbound,
        outboundType: outboundType,
        rule: '',
        domain: 'example.com',
        destination: 'example.com:443',
        network: network,
        source: '10.0.0.2:51000',
        inbound: inbound,
        inboundType: inboundType,
        user: user,
        processInfo: KernelProcessInfo(packageNames: packages),
      );
    }

    engine.debugIngestKernelEvent(
      KernelConnectionsEvent(<KernelConnectionEvent>[
        conn('a1', 'HK 01', 'selector', 'tcp'),
        conn('a2', 'HK 02', 'selector', 'tcp'),
        conn('a3', 'JP 01', 'urltest', 'udp'),
        conn('a4', 'SG 01', 'selector', 'tcp'),
        conn('a5', 'US 01', 'selector', 'udp'),
        conn('a6', 'direct', 'direct', 'tcp'),
        conn('a7', 'direct', 'direct', 'udp'),
        conn('a8', '', '', 'udp'),
        conn('a9', 'block', 'block', 'tcp'),
        conn('a10', 'dns', 'dns', 'udp'),
        conn('i1', 'HK 01', 'selector', 'tcp',
            packages: const <String>[ConnectionOrigin.ownPackage]),
        conn('l1', 'HK 01', 'selector', 'tcp',
            packages: const <String>[],
            inbound: 'lan-in',
            inboundType: 'socks',
            user: 'guest'),
        conn('u1', 'direct', 'direct', 'udp', packages: const <String>[]),
      ]),
    );

    tester.view.physicalSize = const Size(780, 2600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      SkyL10n(
        language: 'zh-Hans',
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          // Reduced motion freezes both particle streams at
          // their initial phase so the golden is deterministic;
          // the streams still render at full density.
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: DashboardPage(
              engine: engine,
              controller: controller,
              exits: const <ExitNode>[],
              selectedExit: null,
              onToggleConnection: () async {},
              onExitSelected: (_) {},
              onOpenInsights: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/traffic_packet_river.png'),
    );
    // 今日流量 tile opens the 流量详细 drawer at the today range.
    await tester.tap(
      find.byKey(const ValueKey<String>('traffic-stat-today')),
    );
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(
      find.byKey(const ValueKey<String>('traffic-detail-range-7')),
    );
    // Let the ChoiceChip selection animation settle so the
    // golden shows 近7天 selected, matching the 7-day data.
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/traffic_detail_sheet.png'),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    engine.dispose();
    controller.dispose();
  });
}
