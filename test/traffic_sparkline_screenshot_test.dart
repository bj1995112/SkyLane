// Local golden harness (excluded from CI like the other
// screenshot tests): the home traffic sparkline fed a
// counter-reset negative spike must stay inside its card and
// never paint through the content below it.
// Run: flutter test --update-goldens \
//   test/traffic_sparkline_screenshot_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/ui/widgets/traffic_sparkline.dart';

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
}

void main() {
  setUpAll(_loadFonts);
  testWidgets('negative spike stays inside the chart box',
      (WidgetTester tester) async {
    final DateTime t = DateTime(2026, 12, 29, 12);
    TrafficPoint p(double down, double up, int i) => TrafficPoint(
          at: t.add(Duration(seconds: i * 2)),
          downloadMbps: down,
          uploadMbps: up,
        );
    // Screenshot repro: normal traffic, one hugely negative
    // counter-reset sample, then normal traffic again. TrafficPoint
    // sanitises at construction; the painter also clamps + clips.
    final List<TrafficPoint> hostile = <TrafficPoint>[
      p(8, 1, 0),
      p(14, 2, 1),
      p(11, 1.5, 2),
      p(-36000, -7200, 3),
      p(18, 2.5, 4),
      p(12, 2, 5),
      p(16, 3, 6),
      p(10, 1.8, 7),
    ];
    final List<TrafficPoint> normal = <TrafficPoint>[
      p(4, 0.8, 0),
      p(9, 1.6, 1),
      p(6, 1.2, 2),
      p(15, 2.4, 3),
      p(11, 2, 4),
      p(17, 2.8, 5),
      p(13, 2.2, 6),
      p(19, 3.1, 7),
    ];

    Widget card(String title, List<TrafficPoint> points) {
      return Builder(
        builder: (BuildContext context) => Container(
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: context.palette.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: context.palette.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(title, style: AppText.of(context).body()),
              const SizedBox(height: 12),
              SizedBox(
                height: 68,
                width: double.infinity,
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: TrafficSparklinePainter(
                      points: points,
                      palette: context.palette,
                      dimmed: false,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Divider(height: 1, color: context.palette.border),
              const SizedBox(height: 12),
              // Stand-in for the session stats below the chart: the
              // spike used to be drawn straight through this row.
              Row(
                children: <Widget>[
                  for (int i = 0; i < 3; i++) ...<Widget>[
                    Expanded(
                      child: Container(
                        height: 28,
                        decoration: BoxDecoration(
                          color: context.palette.surfaceMuted,
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                    if (i < 2) const SizedBox(width: 12),
                  ],
                ],
              ),
            ],
          ),
        ),
      );
    }

    tester.view.physicalSize = const Size(780, 900);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              card('计数器重置尖刺（修复后：落回基线）', hostile),
              card('正常流量', normal),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/traffic_sparkline_spike.png'),
    );
  });
}
