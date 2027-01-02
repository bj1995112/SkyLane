/// Truncation audit regressions: information values wrap or
/// grow at normal size instead of FittedBox-shrinking or
/// single-line ellipsizing (320px / 2x text).
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/platform/installed_apps.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/widgets/app_picker_sheet.dart';
import 'package:skylane/ui/widgets/node_picker.dart';
import 'package:skylane/ui/widgets/log_center.dart';

Widget _probe(Widget child) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: MediaQuery(
      data: const MediaQueryData(
        size: Size(320, 844),
        textScaler: TextScaler.linear(2),
      ),
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  testWidgets('node picker row latency/source grow instead of shrinking at 2x',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    const ExitNode node = ExitNode(
      id: 'fake1',
      name: 'Fake Node',
      regionCode: 'HK',
      regionName: 'Hong Kong',
      city: 'Fake City',
      protocol: 'Hysteria2',
      latencyMs: 12345,
      latencyLabel: '12345 ms',
      jitterMs: 4,
      lossPercent: 0.5,
      score: 100,
      loadPercent: 10,
      uptimePercent: 99,
      downloadMbps: 100,
      uploadMbps: 50,
      exitIp: '192.0.2.1',
      sourceName: 'A Very Long Fake Subscription Source Name',
    );
    await tester.pumpWidget(_probe(
      Padding(
        padding: const EdgeInsets.all(16),
        child: NodePickerRow(node: node, selected: true, onTap: () {}),
      ),
    ));
    expect(tester.takeException(), isNull);
    // Node fields only （协议/延迟/来源）: no score badge, and
    // selected is the check badge, not a 当前 summary field.
    expect(find.text('评分'), findsNothing);
    expect(find.text('当前'), findsNothing);
    // The scroll screen's height is fixed at the configured
    // rows × one row height (定版 2027-01-02): at 320px/2x
    // the 协议 line alone wraps across both visible rows,
    // so 延迟/来源 are not built yet — their wrapped
    // continuation rows scroll into the screen one visual
    // row per step instead of stretching it. Advance the
    // rotation until each line has scrolled in, then check
    // it renders in full: five digits at 2x wider than the
    // old fixed 58px FittedBox column that shrank them
    // back down, no ellipsis, no overflow exception.
    Future<void> scrollUntilFound(Finder finder) async {
      for (int step = 0; step < 8 && finder.evaluate().isEmpty; step++) {
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull);
      }
      expect(finder, findsOneWidget);
    }

    await scrollUntilFound(find.textContaining('12345 ms'));
    final Finder latency = find.textContaining('12345 ms');
    expect(tester.getSize(latency).width, greaterThan(58));
    final Text latencyText = tester.widget<Text>(latency);
    expect(latencyText.maxLines, isNull);
    expect(latencyText.overflow, isNot(TextOverflow.ellipsis));
    // Source is the scroll screen's third line; rotation
    // brings its wrapped rows in. Long scroll lines wrap
    // in full instead of ellipsizing.
    await scrollUntilFound(
        find.textContaining('A Very Long Fake Subscription'));
    final Text subtitle = tester
        .widget<Text>(find.textContaining('A Very Long Fake Subscription'));
    expect(subtitle.maxLines, isNull);
    expect(subtitle.overflow, isNot(TextOverflow.ellipsis));
  });

  testWidgets('app picker shows long name and package in full at 2x',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    const String pkg = 'com.example.a.very.long.package.name.for.testing';
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 844),
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () => showAppPickerSheet(
                  context,
                  initiallySelected: const <String>{},
                  loader: () async => const <InstalledApp>[
                    InstalledApp(
                      name: 'A Very Long Fake Application Name',
                      packageName: pkg,
                      isSystem: false,
                    ),
                  ],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final Text packageText = tester.widget<Text>(find.text(pkg));
    expect(packageText.maxLines, isNull);
    expect(packageText.overflow, isNot(TextOverflow.ellipsis));
  });

  testWidgets('log summary chips are not clipped to 44px at 2x',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(
        const KernelLogEvent('error', '[core] FATAL fake', 0));
    await tester.pumpWidget(_probe(
      Padding(
        padding: const EdgeInsets.all(16),
        child: LogCenterBody(engine: engine),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    // The chip row grows past the old fixed 44px height so the
    // 2x label is fully visible.
    expect(tester.getSize(find.textContaining('全部').first).height,
        greaterThan(24));
  });
}
