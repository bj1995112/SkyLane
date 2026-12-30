// Local golden harness (excluded from CI like the other
// screenshot tests): the approved default orb with its
// three-line node information, all five connection-orb styles
// (the default graphic heads the list) and the settings editor
// with its live preview and node-information switches.
// Run: flutter test --update-goldens \
//   test/connection_orb_screenshot_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/widgets/connection_orb.dart';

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

Widget _reducedMotion(Widget child) {
  return Builder(
    builder: (BuildContext context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: child,
    ),
  );
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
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
    await _loadFonts();
  });

  testWidgets('connection orb styles', (tester) async {
    const List<(String, String)> styles = <(String, String)>[
      (ConnectionOrbStyles.rainbowParticles, '彩虹粒子 · 默认推荐'),
      (ConnectionOrbStyles.glassCloud, '玻璃云球'),
      (ConnectionOrbStyles.deepSpace, '深空粒子'),
      (ConnectionOrbStyles.earthRoute, '地球航线'),
      (ConnectionOrbStyles.minimalBreathing, '极简呼吸'),
    ];
    tester.view.physicalSize = const Size(780, 1960);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      SkyL10n(
        language: 'zh-Hans',
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          home: Scaffold(
            backgroundColor: const Color(0xFFF6F2EA),
            body: _reducedMotion(
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      const Text(
                        '连接圆环样式',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text('顺时针转动 · 中间只显示已连接'),
                      const SizedBox(height: 18),
                      Expanded(
                        child: GridView.count(
                          crossAxisCount: 2,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 14,
                          childAspectRatio: 0.68,
                          physics: const NeverScrollableScrollPhysics(),
                          children: <Widget>[
                            for (final (String style, String label) in styles)
                              Container(
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(26),
                                ),
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: <Widget>[
                                    ConnectionOrbPreview(
                                      style: style,
                                      seedColor: const Color(0xFF5B4BDB),
                                      speedPercent: 100,
                                      particlesEnabled: true,
                                      label: '已连接',
                                      size: 118,
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      label,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    if (style ==
                                        ConnectionOrbStyles
                                            .rainbowParticles) ...<Widget>[
                                      const SizedBox(height: 6),
                                      const FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: ConnectionOrbNodeInfo(
                                          showNodeName: true,
                                          showPoolMode: true,
                                          showLatency: true,
                                          showProtocolRegion: true,
                                          showProbeTime: true,
                                          nodeName: '香港01 · 专线',
                                          latencyLabel: '66ms',
                                          latencyColor: Color(0xFF16836B),
                                          poolModeLabel: 'Proxy池 · 自动',
                                          protocolRegionLabel: 'VLESS · 中国香港',
                                          probeTimeLabel:
                                              '20:56 已测速 · 下次测速 21:11',
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/connection_orb_styles.png'),
    );
  });

  testWidgets('connection orb default graphic with node information',
      (tester) async {
    tester.view.physicalSize = const Size(780, 1040);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      SkyL10n(
        language: 'zh-Hans',
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          home: Scaffold(
            backgroundColor: const Color(0xFFF6F2EA),
            body: _reducedMotion(
              SafeArea(
                child: Center(
                  child: Container(
                    width: 350,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(28),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 24,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        ConnectionOrbPreview(
                          style: ConnectionOrbStyles.rainbowParticles,
                          seedColor: const Color(0xFF5B4BDB),
                          speedPercent: 100,
                          particlesEnabled: true,
                          label: '已连接',
                          size: 216,
                        ),
                        const SizedBox(height: 12),
                        const ConnectionOrbNodeInfo(
                          showNodeName: true,
                          showPoolMode: true,
                          showLatency: true,
                          showProtocolRegion: true,
                          showProbeTime: true,
                          nodeName: '香港01 · 专线',
                          latencyLabel: '66ms',
                          latencyColor: Color(0xFF16836B),
                          poolModeLabel: 'Proxy池 · 自动',
                          protocolRegionLabel: 'VLESS · 中国香港',
                          probeTimeLabel: '20:56 已测速 · 下次测速 21:11',
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/connection_orb_default.png'),
    );
  });

  testWidgets('connection orb settings editor', (tester) async {
    final AppController controller = AppController();
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    tester.view.physicalSize = const Size(780, 5000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      SkyL10n(
        language: 'zh-Hans',
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          home: Scaffold(
            body: _reducedMotion(
              SettingsPage(engine: engine, controller: controller),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('显示与省电').first);
    await tester.pump();
    final Finder row = find.byKey(const ValueKey<String>('probe-row-连接圆环样式'));
    await tester.ensureVisible(row);
    await tester.pump();
    await tester.tap(row);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.drag(find.byType(ListView), const Offset(0, 260));
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/connection_orb_settings.png'),
    );
  });
}
