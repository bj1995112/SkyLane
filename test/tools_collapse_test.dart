/// 工具页收敛：全部组默认折叠只露组头摘要，展开状态持久化，
/// 节点测速与带宽测速合并为一个「测速」入口。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/tools_page.dart';

Widget _wrap(Widget child, {double textScale = 1}) => MaterialApp(
      theme: AppTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(body: child),
      ),
    );

void main() {
  test('toolsExpandedGroups 默认全折叠，JSON 往返与白名单', () {
    expect(AppSettings().toolsExpandedGroups, isEmpty);
    final AppSettings restored = AppSettings.fromJson(
      AppSettings(toolsExpandedGroups: <String>['diag', 'bogus']).toJson(),
    );
    expect(restored.toolsExpandedGroups, <String>['diag']);
    expect(
      AppSettings.fromJson(<String, dynamic>{}).toolsExpandedGroups,
      isEmpty,
    );
  });

  testWidgets('默认只露三组组头摘要，点开才展开且状态保存', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    await tester.pumpWidget(
      _wrap(ToolsPage(engine: engine, controller: controller)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    for (final String title in <String>[
      '诊断与测速',
      '连接与系统',
      '应用与数据',
    ]) {
      expect(find.text(title), findsOneWidget, reason: title);
    }
    // Entries hidden until expanded.
    for (final String entry in <String>[
      '泄漏检测',
      '网络诊断',
      '测速',
      '自动化',
      '语言',
    ]) {
      expect(find.text(entry), findsNothing, reason: entry);
    }
    await tester.tap(find.byKey(const ValueKey<String>('tools-group-diag')));
    await tester.pump(const Duration(milliseconds: 300));
    // 链路追踪/泄漏/解锁三入口在诊断组最前，其后才是其余工具。
    for (final String entry in <String>[
      '链路追踪',
      '泄漏检测',
      '解锁检测',
      '网络诊断',
      '测速',
      'STUN / NAT 检测',
      'DNS 追踪',
      'LocalPing 延迟检测',
    ]) {
      expect(find.text(entry), findsOneWidget, reason: entry);
    }
    await tester.drag(find.byType(ListView).first, const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 300));
    double y(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(y('链路追踪'), lessThan(y('泄漏检测')));
    expect(y('泄漏检测'), lessThan(y('解锁检测')));
    expect(y('解锁检测'), lessThan(y('网络诊断')));
    expect(y('网络诊断'), lessThan(y('测速')));
    expect(y('测速'), lessThan(y('STUN / NAT 检测')));
    expect(y('STUN / NAT 检测'), lessThan(y('DNS 追踪')));
    expect(y('DNS 追踪'), lessThan(y('LocalPing 延迟检测')));
    // Leak entry opens only the leak probe, no embedded tabs.
    await tester.ensureVisible(find.text('泄漏检测'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('泄漏检测'));
    await tester.pumpAndSettle();
    expect(find.text('解锁检测'), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await tester.pump(const Duration(milliseconds: 400));
    // Merged: the two speed tools are not separate rows.
    expect(find.text('立即测速全部节点'), findsNothing);
    expect(find.text('带宽测速'), findsNothing);
    expect(controller.settings.toolsExpandedGroups, contains('diag'));
    // Speed chooser offers both real tools.
    await tester.ensureVisible(find.text('测速'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('测速'));
    await tester.pumpAndSettle();
    expect(find.text('立即测速全部节点'), findsOneWidget);
    expect(find.text('带宽测速'), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await tester.pump(const Duration(milliseconds: 400));
    // Collapse again persists.
    await tester
        .ensureVisible(find.byKey(const ValueKey<String>('tools-group-diag')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey<String>('tools-group-diag')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('网络诊断'), findsNothing);
    expect(controller.settings.toolsExpandedGroups, isNot(contains('diag')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('320px + 2x 字号折叠组头无溢出', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    await tester.pumpWidget(
      _wrap(
        ToolsPage(engine: engine, controller: controller),
        textScale: 2,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView).first, const Offset(0, -800));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  });
}
