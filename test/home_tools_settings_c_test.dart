/// C 包 （首页/工具/设置）: settings search + group folding,
/// numeric unsaved state with blur auto-save, automation
/// delete confirm + undo.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/pages/tools_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpSettings(
    WidgetTester tester,
    AppController controller,
    EngineController engine,
  ) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('settings search filters groups; 内核高级 folded by default',
      (tester) async {
    final AppController controller = AppController();
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await pumpSettings(tester, controller, engine);

    // Longest group starts folded: header visible, rows not built.
    expect(find.text('内核高级'), findsOneWidget);
    expect(find.text('内核缓存文件'), findsNothing);

    // Search finds it by keyword and force-expands.
    await tester.enterText(find.byType(TextField).first, 'clash');
    await tester.pump();
    expect(find.text('内核高级'), findsOneWidget);
    expect(find.text('测速与省电'), findsNothing);
    // Row-level search result + the force-expanded row itself.
    expect(find.text('Clash API 兼容'), findsNWidgets(2));

    // Clearing search restores all groups.
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pump();
    expect(find.text('测速与省电'), findsOneWidget);
  });

  testWidgets('numeric field shows 未保存 and auto-saves on blur', (tester) async {
    final AppController controller = AppController();
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await pumpSettings(tester, controller, engine);

    expect(controller.settings.tunMtu, 9000);
    // Groups start folded; expand TUN first.
    await tester.tap(find.text('TUN'));
    await tester.pump();
    final Finder mtuField = find.widgetWithText(TextField, '9000');
    await tester.ensureVisible(mtuField);
    await tester.pump();
    await tester.enterText(mtuField, '1500');
    await tester.pump();
    // Dirty state is visible before saving.
    expect(find.textContaining('未保存'), findsWidgets);
    expect(controller.settings.tunMtu, 9000);

    // Leaving the field auto-saves.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(controller.settings.tunMtu, 1500);
  });

  testWidgets('automation delete asks, then undo restores', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    controller.settings.automationRules.add(
      AutomationRule(id: 'r1', name: '到家断开', ssid: 'HomeWiFi'),
    );
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolsPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('tools-group-system')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('自动化').last);
    await tester.pump();
    await tester.tap(find.text('自动化').last);
    await tester.pumpAndSettle();
    expect(find.text('到家断开'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    expect(find.text('删除自动化规则？'), findsOneWidget);
    // Cancel keeps the rule.
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(controller.settings.automationRules, hasLength(1));

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(controller.settings.automationRules, isEmpty);

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(controller.settings.automationRules, hasLength(1));
    expect(controller.settings.automationRules.single.name, '到家断开');
  });
}
