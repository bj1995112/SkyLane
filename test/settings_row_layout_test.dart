/// Row-layout regression: wide trailing controls must not squeeze
/// explanations into ellipsis or shrink values with FittedBox.
/// Covers the 自动 mode expandable row, SkyRow
/// subtitle wrapping, SkyDropdownRow long labels, SkyPrimaryButton
/// long labels and SectionCard trailing squeeze. All data is fake.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';
import 'package:skylane/ui/widgets/section_card.dart';

Widget _probe(Widget child) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: SkyL10n(
      language: 'zh-Hans',
      child: Scaffold(body: child),
    ),
  );
}

bool _exceeded(WidgetTester tester, String text) {
  final RenderParagraph paragraph =
      tester.renderObject<RenderParagraph>(find.text(text).first);
  return paragraph.didExceedMaxLines;
}

void main() {
  testWidgets('自动模式行：折叠一行，展开说明全宽不截断且可自定义输入', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController controller = AppController();
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SettingsPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('测速规则'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    // 折叠列表：标题与当前值一行，说明与自定义输入不占地方。
    expect(find.text('自动'), findsOneWidget);
    expect(find.text('15 分钟 · 50ms'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('probe-row-自动')));
    await tester.pump();
    expect(tester.takeException(), isNull);

    const String subtitle = '自动池按间隔测速，快过容差才换节点';
    expect(find.text(subtitle), findsOneWidget);
    expect(_exceeded(tester, subtitle), isFalse, reason: '展开说明全宽折行，尾部不得被截断');
    // 值为主标签、无徽标；自定义是次级末行，点开才出编辑器，
    // 单位是 chips 不再单占一行。
    final Finder panel =
        find.byKey(const ValueKey<String>('probe-panel-自动测试间隔'));
    expect(find.descendant(of: panel, matching: find.text('15 分钟')),
        findsOneWidget);
    expect(find.text('均衡'), findsNothing);
    expect(find.text('推荐'), findsNothing);
    expect(find.text('自定义…'), findsWidgets);
    expect(find.byKey(const ValueKey<String>('probe-custom-自动测试间隔')),
        findsNothing);
    await tester
        .tap(find.byKey(const ValueKey<String>('probe-custom-row-自动测试间隔')));
    await tester.pump();
    final Finder custom =
        find.byKey(const ValueKey<String>('probe-custom-自动测试间隔'));
    expect(find.descendant(of: custom, matching: find.byType(TextField)),
        findsOneWidget);
    expect(
        find.descendant(of: custom, matching: find.text('单位')), findsNothing);
    expect(
        find.descendant(
            of: custom,
            matching: find.byKey(const ValueKey<String>('probe-unit-分钟'))),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('SkyRow 长说明被宽 trailing 挤压时折行不截断', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const String subtitle = '这是一段很长的说明文字，用来验证右侧控件很宽时'
        '说明列变窄也只是折行变高，尾部的关键信息不会被省略号吃掉';
    await tester.pumpWidget(_probe(
      const Padding(
        padding: EdgeInsets.all(16),
        child: SkyRow(
          icon: Icons.info_outline,
          color: AppColors.catBlue,
          title: '示例行',
          subtitle: subtitle,
          trailing: SizedBox(width: 120, child: Text('右侧控件占位')),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(_exceeded(tester, subtitle), isFalse);
  });

  testWidgets('SkyDropdownRow 长选项标签在上限内折行不省略', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_probe(
      Padding(
        padding: const EdgeInsets.all(16),
        child: SkyDropdownRow(
          icon: Icons.battery_charging_full_outlined,
          color: AppColors.catGreenStrong,
          title: '充电状态',
          subtitle: '说明文字保持完整',
          options: const <(String, String)>[
            ('charging', '充电时（含已充满）'),
            ('discharging', '未充电时'),
          ],
          value: 'charging',
          onChanged: (_) {},
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('充电时（含已充满）'), findsOneWidget);
    expect(_exceeded(tester, '充电时（含已充满）'), isFalse);
    expect(_exceeded(tester, '说明文字保持完整'), isFalse);
  });

  testWidgets('SkyPrimaryButton 长标签折行且按钮长高，不省略', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const String label = '应用这组 DNS 服务器配置并立即生效';
    await tester.pumpWidget(_probe(
      Padding(
        padding: const EdgeInsets.all(16),
        child: SizedBox(
          width: 180,
          child: SkyPrimaryButton(
            label: label,
            height: 44,
            expand: true,
            onPressed: () {},
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(_exceeded(tester, label), isFalse);
    expect(
      tester.getSize(find.byType(SkyPrimaryButton)).height,
      greaterThan(44),
    );
  });

  testWidgets('SectionCard 宽 trailing 不挤爆标题列', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const String subtitle = '卡片副标题同样完整折行，不被右侧操作挤掉尾部';
    await tester.pumpWidget(_probe(
      const Padding(
        padding: EdgeInsets.all(16),
        child: SectionCard(
          title: '卡片标题',
          subtitle: subtitle,
          trailing: SizedBox(width: 220, child: Text('很宽的右侧操作区')),
          child: Text('正文'),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    // 流式卡定版：宽 trailing 是右侧开关列的主操作，
    // 标题/副标题在左侧距开关一字处换行往下流、卡高
    // 随内容长，不截断不省略（旧滚动屏单行省略口径
    // 已作废），宽操作本身也不被挤爆。
    expect(_exceeded(tester, '卡片标题'), isFalse);
    expect(find.text(subtitle), findsOneWidget);
    expect(_exceeded(tester, subtitle), isFalse);
    expect(_exceeded(tester, '很宽的右侧操作区'), isFalse);
  });
}
