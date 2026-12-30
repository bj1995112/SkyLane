import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/platform/installed_apps.dart';
import 'package:skylane/ui/widgets/app_picker_sheet.dart';

const List<InstalledApp> _fakeApps = <InstalledApp>[
  InstalledApp(name: '微信', packageName: 'com.tencent.mm', isSystem: false),
  InstalledApp(name: '哔哩哔哩', packageName: 'tv.danmaku.bili', isSystem: false),
  InstalledApp(name: '设置', packageName: 'com.android.settings', isSystem: true),
];

Future<List<String>?> _openPicker(
  WidgetTester tester, {
  Set<String> initiallySelected = const <String>{},
}) async {
  List<String>? result;
  bool done = false;
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () async {
              result = await showAppPickerSheet(
                context,
                initiallySelected: initiallySelected,
                loader: () async => _fakeApps,
              );
              done = true;
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  expect(done, isFalse);
  return result;
}

void main() {
  test('splitPackageNames splits commas and whitespace', () {
    expect(
      splitPackageNames('com.tencent.mm, tv.danmaku.bili，com.example.app'),
      <String>['com.tencent.mm', 'tv.danmaku.bili', 'com.example.app'],
    );
    expect(splitPackageNames('  '), isEmpty);
  });

  testWidgets('picker hides system apps until toggle, multi-selects',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    List<String>? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                picked = await showAppPickerSheet(
                  context,
                  initiallySelected: const <String>{'com.tencent.mm'},
                  loader: () async => _fakeApps,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('选择应用'), findsOneWidget);
    expect(find.text('微信'), findsOneWidget);
    expect(find.text('设置'), findsNothing); // system hidden by default
    expect(find.text('确定（1）'), findsOneWidget); // pre-selected

    await tester.tap(find.text('哔哩哔哩'));
    await tester.pumpAndSettle();
    expect(find.text('确定（2）'), findsOneWidget);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.text('设置'), findsOneWidget);

    // Search filters by package name too.
    await tester.enterText(find.byType(TextField), 'danmaku');
    await tester.pumpAndSettle();
    expect(find.text('哔哩哔哩'), findsOneWidget);
    expect(find.text('微信'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();

    await tester.tap(find.text('确定（2）'));
    await tester.pumpAndSettle();
    expect(picked, <String>['com.tencent.mm', 'tv.danmaku.bili']);
  });

  testWidgets('picker screenshot', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await _openPicker(tester,
        initiallySelected: const <String>{'com.tencent.mm'});
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/app_picker.png'),
    );
  });

  testWidgets('single picker returns real app, no manual package row',
      (WidgetTester tester) async {
    InstalledApp? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                picked = await showSingleAppPickerSheet(
                  context,
                  loader: () async => _fakeApps,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('手动添加包名'), findsNothing);
    expect(find.text('微信'), findsOneWidget);
    expect(find.text('com.tencent.mm'), findsOneWidget);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    expect(picked?.name, '微信');
    expect(picked?.packageName, 'com.tencent.mm');
  });
}
