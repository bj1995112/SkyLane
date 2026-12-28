// Screenshot harness (not shipped): renders pages at phone size to PNG
// goldens under test/goldens/. Run:
//   flutter test --update-goldens test/screenshot_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_shell.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';

final AppController _appController = AppController();
final EngineController _engine = EngineController(app: _appController);

Future<void> _loadFonts() async {
  final Uint8List cjk = await File(
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
  ).readAsBytes();
  final Uint8List cjkBold = await File(
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
  ).readAsBytes();
  for (final String family in <String>[
    'Space Grotesk',
    'Inter',
    'JetBrains Mono',
    'Roboto',
    'PingFang SC',
    'sans-serif',
  ]) {
    final FontLoader loader = FontLoader(family)
      ..addFont(Future<ByteData>.value(ByteData.sublistView(cjk)))
      ..addFont(Future<ByteData>.value(ByteData.sublistView(cjkBold)));
    await loader.load();
  }
  final File icons = File(
    '../../tools/flutter/bin/cache/artifacts/material_fonts/'
    'MaterialIcons-Regular.otf',
  );
  if (icons.existsSync()) {
    final Uint8List bytes = await icons.readAsBytes();
    final FontLoader loader = FontLoader('MaterialIcons')
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  }
}

Widget _app(ThemeMode mode) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.light(),
    darkTheme: AppTheme.dark(),
    themeMode: mode,
    home: AppShell(
      appController: _appController,
      engine: _engine,
      themeMode: mode,
      onThemeModeChanged: (_) {},
    ),
  );
}

void main() {
  setUpAll(() async {
    await _loadFonts();
    // No native kernel in tests: answer method calls with null and
    // keep the event stream silent instead of throwing.
    const MethodChannel methods =
        MethodChannel('com.bj1995112.skylane/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events =
        MethodChannel('com.bj1995112.skylane/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  for (final (String name, ThemeMode mode) in <(String, ThemeMode)>[
    ('light', ThemeMode.light),
    ('dark', ThemeMode.dark),
  ]) {
    testWidgets('proxy $name', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_app(mode));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('代理').last);
      await tester.pump(const Duration(milliseconds: 600));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/proxy_$name.png'),
      );
    });

    testWidgets('strategy $name', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_app(mode));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('策略').last);
      await tester.pump(const Duration(milliseconds: 600));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/strategy_$name.png'),
      );
    });
  }
}
