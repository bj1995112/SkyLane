/// Row-layout regression: wide trailing controls must not squeeze
/// explanations into ellipsis or shrink values with FittedBox.
/// Covers the urltest interval stepper (stacked layout), SkyRow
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
  testWidgets('urltest 间隔行：说明全宽不截断，步进器在说明下方且数值不缩字',
      (WidgetTester tester) async {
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
    await tester.tap(find.text('测速与省电'));
    await tester.pump();
    await tester.tap(find.text('高级（单项微调）'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    const String subtitle = '自动选优重新测速排名的周期，智能模式取一半'
        '（下限 1 分钟）· 推荐 15 分钟 · 热重载';
    expect(find.text('urltest 测试间隔'), findsOneWidget);
    expect(find.text(subtitle), findsOneWidget);
    expect(_exceeded(tester, subtitle), isFalse,
        reason: '说明尾部「推荐 15 分钟 · 热重载」不得被截断');

    // Value at full size in its fixed-width slot, no FittedBox.
    // (「15 分钟」 also appears as a chip above; pick the bold
    // 16px stepper value.)
    Finder stepperValue(String text) => find.byWidgetPredicate(
          (Widget w) =>
              w is Text &&
              w.data == text &&
              w.style?.fontSize == AppType.bodyStrong,
        );
    expect(stepperValue('15 分钟'), findsOneWidget);
    expect(
      find.ancestor(
          of: stepperValue('15 分钟'), matching: find.byType(FittedBox)),
      findsNothing,
    );
    final Text value = tester.widget<Text>(stepperValue('15 分钟'));
    expect(value.style?.fontWeight, FontWeight.w700);
    expect(
      tester
          .renderObject<RenderParagraph>(stepperValue('15 分钟'))
          .didExceedMaxLines,
      isFalse,
    );

    // Stepper sits below the subtitle, buttons keep 44 targets.
    final double subtitleBottom = tester.getBottomLeft(find.text(subtitle)).dy;
    final Finder minus = find.byTooltip('减少');
    final Finder plus = find.byTooltip('增加');
    expect(tester.getTopLeft(minus).dy, greaterThanOrEqualTo(subtitleBottom));
    expect(tester.getSize(minus).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(minus).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(plus).width, greaterThanOrEqualTo(44));
    // Value slot is the fixed ~72 wide, centred between buttons.
    expect(
      tester.getCenter(stepperValue('15 分钟')).dx,
      closeTo(
        (tester.getCenter(minus).dx + tester.getCenter(plus).dx) / 2,
        1,
      ),
    );

    await tester.tap(plus);
    await tester.pump();
    expect(controller.settings.urltestIntervalMinutes, 16);
    expect(stepperValue('16 分钟'), findsOneWidget);
    await tester.tap(minus);
    await tester.pump();
    expect(controller.settings.urltestIntervalMinutes, 15);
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
    expect(_exceeded(tester, subtitle), isFalse);
  });
}
