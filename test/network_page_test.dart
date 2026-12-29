import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/network_page.dart';

void main() {
  testWidgets('network diagnosis page: verdict card and sections',
      (tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    tester.view.physicalSize = const Size(780, 4400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: NetworkPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('网络诊断'), findsWidgets);
    expect(find.text('尚未诊断'), findsOneWidget);
    expect(find.text('一键全面诊断'), findsOneWidget);
    expect(find.text('探测域名'), findsOneWidget);
    // Candidates are in the field dropdown, not铺满 chips.
    expect(find.text('chat.openai.com'), findsNothing);
    await tester.tap(find.byTooltip('候选网址'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('www.bilibili.com'), findsOneWidget);
    expect(find.text('当前连接'), findsOneWidget);
    expect(find.text('本机网卡'), findsOneWidget);
    // Let the interface-list timeout timer fire in fake time.
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
    controller.dispose();
  });
}
